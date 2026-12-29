import Foundation
import Testing
import os
@testable import CompanionClient

// MARK: - Mock URLProtocol for HTTP Tests

final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let handlerLock = OSAllocatedUnfairLock<Handler?>(initialState: nil)

    static func setHandler(_ handler: Handler?) {
        handlerLock.withLock { $0 = handler }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = Self.handlerLock.withLock { $0 }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

// MARK: - Model & Envelope Tests

@Suite("Companion Models & Envelopes")
struct CompanionModelTests {
    @Test("Decode NowPlayingState and WebSocket server envelopes matching companion-api.md")
    func decodeNowPlayingAndEnvelopes() throws {
        let json = """
        {
          "type": "now_playing",
          "payload": {
            "tier": "session",
            "packageName": "com.google.android.youtube.tv",
            "appName": "YouTube",
            "title": "Video Title",
            "subtitle": "Channel Name",
            "artworkHash": "a1b2c3d4",
            "isPlaying": true,
            "positionMs": 45200,
            "bufferedPositionMs": 92000,
            "durationMs": 600000,
            "isLive": false,
            "playbackSpeed": 1.0,
            "canSeek": true,
            "canPause": true,
            "canSkipNext": true,
            "canSkipPrevious": true,
            "canSetPlaybackSpeed": true,
            "queue": [
              {
                "queueId": 123,
                "title": "Next Video Title",
                "subtitle": "Channel Name"
              }
            ],
            "customActions": [
              {
                "id": "toggle_danmaku",
                "label": "关闭弹幕",
                "active": true
              },
              {
                "id": "refresh_stream",
                "label": "刷新画面"
              }
            ],
            "timestampMs": 1734681234567
          }
        }
        """

        let envelope = try JSONDecoder().decode(CompanionServerEnvelope.self, from: Data(json.utf8))
        guard case .nowPlaying(let state) = envelope.event else {
            Issue.record("Expected nowPlaying event")
            return
        }

        #expect(state.tier == .session)
        #expect(state.packageName == "com.google.android.youtube.tv")
        #expect(state.appName == "YouTube")
        #expect(state.title == "Video Title")
        #expect(state.subtitle == "Channel Name")
        #expect(state.artworkHash == "a1b2c3d4")
        #expect(state.isPlaying == true)
        #expect(state.positionMs == 45_200)
        #expect(state.bufferedPositionMs == 92_000)
        #expect(state.durationMs == 600_000)
        #expect(state.isLive == false)
        #expect(state.playbackSpeed == 1.0)
        #expect(state.canSeek == true)
        #expect(state.canPause == true)
        #expect(state.canSkipNext == true)
        #expect(state.canSkipPrevious == true)
        #expect(state.canSetPlaybackSpeed == true)
        #expect(state.queue == [MediaQueueItem(queueId: 123, title: "Next Video Title", subtitle: "Channel Name")])
        #expect(state.customActions == [
            MediaCustomAction(id: "toggle_danmaku", label: "关闭弹幕", active: true),
            MediaCustomAction(id: "refresh_stream", label: "刷新画面", active: false),
        ])
        #expect(state.timestampMs == 1_734_681_234_567)

        // Audio fallback tier & sparse payload defaults
        let fallbackJSON = #"{"tier":"audio_fallback","packageName":"dev.aaa1115910.bv2","isPlaying":true}"#
        let fallbackState = try JSONDecoder().decode(NowPlayingState.self, from: Data(fallbackJSON.utf8))
        #expect(fallbackState.tier == .audioFallback)
        #expect(fallbackState.canSeek == false)
        #expect(fallbackState.bufferedPositionMs == 0)
        #expect(fallbackState.durationMs == 0)
        #expect(fallbackState.isLive == false)
        #expect(fallbackState.canSetPlaybackSpeed == false)
        #expect(fallbackState.queue.isEmpty)

        // Live session payload
        let liveJSON = #"{"tier":"session","isPlaying":true,"durationMs":0,"isLive":true}"#
        let liveState = try JSONDecoder().decode(NowPlayingState.self, from: Data(liveJSON.utf8))
        #expect(liveState.tier == .session)
        #expect(liveState.isLive == true)

        // Audio output WebSocket envelope
        let audioJSON = """
        {
          "type": "audio_output",
          "audioOutput": {
            "activeRoute": "bluetooth",
            "activeDeviceAddress": "AA:BB:CC:DD:EE:FF",
            "activeDeviceName": "AirPods Pro",
            "activeDeviceBattery": 85,
            "bluetoothEnabled": true,
            "permissionGranted": true,
            "accessibilityEnabled": true,
            "muteOnDisconnect": true,
            "preferredDeviceAddress": "AA:BB:CC:DD:EE:FF",
            "preferredDeviceName": "AirPods Pro",
            "autoReconnectEnabled": true,
            "autoDisconnectOnSleep": true,
            "devices": [
              {
                "address": "AA:BB:CC:DD:EE:FF",
                "name": "AirPods Pro",
                "connected": true,
                "active": true,
                "batteryLevel": 85
              }
            ],
            "lastDisconnectDeviceName": "AirPods Pro",
            "lastDisconnectAutoMuted": true,
            "lastDisconnectTimestampMs": 1734681239999
          }
        }
        """
        let audioEnvelope = try JSONDecoder().decode(CompanionServerEnvelope.self, from: Data(audioJSON.utf8))
        guard case .audioOutput(let audioState) = audioEnvelope.event else {
            Issue.record("Expected audioOutput event")
            return
        }
        #expect(audioState.activeRoute == .bluetooth)
        #expect(audioState.activeDeviceName == "AirPods Pro")
        #expect(audioState.activeDeviceBattery == 85)
        #expect(audioState.preferredDeviceName == "AirPods Pro")
        #expect(audioState.autoReconnectEnabled == true)
        #expect(audioState.autoDisconnectOnSleep == true)
        #expect(audioState.devices.count == 1)
        #expect(audioState.lastDisconnectAutoMuted == true)

        // PureLive audio fallback payload
        let pureLiveJSON = #"{"tier":"audio_fallback","packageName":"com.mystyle.purelive.tv","appName":"PureLive","title":"LPL Live Room","isPlaying":true,"isLive":true,"canSeek":false}"#
        let pureLiveState = try JSONDecoder().decode(NowPlayingState.self, from: Data(pureLiveJSON.utf8))
        #expect(pureLiveState.tier == .audioFallback)
        #expect(pureLiveState.packageName == "com.mystyle.purelive.tv")
        #expect(pureLiveState.title == "LPL Live Room")
        #expect(pureLiveState.isLive == true)
        #expect(pureLiveState.canSeek == false)

        // VolumeStatusResponse & CompanionVolumeAction schema
        let volJSON = #"{"ok":true,"volume":14,"maxVolume":25,"muted":false}"#
        let volStatus = try JSONDecoder().decode(VolumeStatusResponse.self, from: Data(volJSON.utf8))
        #expect(volStatus == VolumeStatusResponse(ok: true, volume: 14, maxVolume: 25, muted: false))
        #expect(CompanionVolumeAction.up.rawValue == "up")
        #expect(CompanionVolumeAction.down.rawValue == "down")
        #expect(CompanionVolumeAction.muteToggle.rawValue == "mute_toggle")

        let pongJSON = #"{"type":"pong","timestampMs":1734681234567}"#
        let pongEnvelope = try JSONDecoder().decode(CompanionServerEnvelope.self, from: Data(pongJSON.utf8))
        #expect(pongEnvelope.event == .pong(timestampMs: 1_734_681_234_567))

        let volumeEventJSON = #"{"type":"volume","volume":16,"maxVolume":25,"muted":false}"#
        let volumeEnvelope = try JSONDecoder().decode(CompanionServerEnvelope.self, from: Data(volumeEventJSON.utf8))
        #expect(volumeEnvelope.event == .volume(volume: 16, maxVolume: 25, muted: false))
    }

    @Test("Encode WebSocket client commands matching companion-api.md schema")
    func encodeClientCommands() throws {
        let encoder = JSONEncoder()

        func decodeDict(_ cmd: CompanionClientCommand) throws -> [String: Any] {
            let data = try encoder.encode(cmd)
            return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        let seek = try decodeDict(.seek(positionMs: 120_000))
        #expect(seek["type"] as? String == "seek")
        #expect(seek["positionMs"] as? Int == 120_000)

        let seekRel = try decodeDict(.seekRelative(deltaMs: -10_000))
        #expect(seekRel["type"] as? String == "seek_relative")
        #expect(seekRel["deltaMs"] as? Int == -10_000)

        let action = try decodeDict(.mediaAction(.toggle))
        #expect(action["type"] as? String == "media_action")
        #expect(action["action"] as? String == "toggle")

        let setSpeed = try decodeDict(.setSpeed(speed: 1.5))
        #expect(setSpeed["type"] as? String == "set_speed")
        #expect(setSpeed["speed"] as? Double == 1.5)

        let skipQueue = try decodeDict(.skipQueueItem(queueId: 123))
        #expect(skipQueue["type"] as? String == "skip_queue_item")
        #expect(skipQueue["queueId"] as? Int == 123)

        let customAction = try decodeDict(.customAction(action: "toggle_danmaku"))
        #expect(customAction["type"] as? String == "custom_action")
        #expect(customAction["action"] as? String == "toggle_danmaku")

        let launch = try decodeDict(.launchApp(packageName: "com.edde746.plezy"))
        #expect(launch["type"] as? String == "launch_app")
        #expect(launch["packageName"] as? String == "com.edde746.plezy")

        let setVol = try decodeDict(.setVolume(volume: 18, showUi: true))
        #expect(setVol["type"] as? String == "set_volume")
        #expect(setVol["volume"] as? Int == 18)
        #expect(setVol["showUi"] as? Bool == true)

        let ping = try decodeDict(.ping)
        #expect(ping["type"] as? String == "ping")
    }
}

// MARK: - Playback Progress Interpolator Tests

@Suite("PlaybackProgressInterpolator")
struct PlaybackProgressInterpolatorTests {
    @Test("Interpolates playing position at 1x and 1.5x speeds")
    func playingInterpolation() {
        let t0: Int64 = 1_700_000_000_000
        let tPlus5s = Date(timeIntervalSince1970: Double(t0 + 5_000) / 1000.0)

        let pos1x = PlaybackProgressInterpolator.currentPositionMs(
            positionMs: 45_200,
            durationMs: 600_000,
            playbackSpeed: 1.0,
            isPlaying: true,
            timestampMs: t0,
            at: tPlus5s
        )
        #expect(pos1x == 50_200)

        let pos15x = PlaybackProgressInterpolator.currentPositionMs(
            positionMs: 10_000,
            durationMs: 600_000,
            playbackSpeed: 1.5,
            isPlaying: true,
            timestampMs: t0,
            at: tPlus5s
        )
        #expect(pos15x == 17_500)
    }

    @Test("Paused playback stays frozen and clamps within bounds")
    func pausedAndBounds() {
        let t0: Int64 = 1_700_000_000_000
        let tPlus30s = Date(timeIntervalSince1970: Double(t0 + 30_000) / 1000.0)

        let paused = PlaybackProgressInterpolator.currentPositionMs(
            positionMs: 45_200,
            durationMs: 600_000,
            playbackSpeed: 1.0,
            isPlaying: false,
            timestampMs: t0,
            at: tPlus30s
        )
        #expect(paused == 45_200)

        // Past end clamps to durationMs
        let clampedEnd = PlaybackProgressInterpolator.currentPositionMs(
            positionMs: 590_000,
            durationMs: 600_000,
            playbackSpeed: 1.0,
            isPlaying: true,
            timestampMs: t0,
            at: tPlus30s
        )
        #expect(clampedEnd == 600_000)

        // Negative clock skew (timestampMs ahead of local clock) does not jump backwards
        let beforeTimestamp = Date(timeIntervalSince1970: Double(t0 - 3_000) / 1000.0)
        let skewProtected = PlaybackProgressInterpolator.currentPositionMs(
            positionMs: 45_200,
            durationMs: 600_000,
            playbackSpeed: 1.0,
            isPlaying: true,
            timestampMs: t0,
            at: beforeTimestamp
        )
        #expect(skewProtected == 45_200)

        // Negative base position clamps to 0
        let negativeBase = PlaybackProgressInterpolator.currentPositionMs(
            positionMs: -500,
            durationMs: 600_000,
            playbackSpeed: 1.0,
            isPlaying: false,
            timestampMs: t0,
            at: tPlus30s
        )
        #expect(negativeBase == 0)

        // Live stream (durationMs == 0): advances without upper clamp, fraction == 0
        let liveState = NowPlayingState(
            tier: .session,
            isPlaying: true,
            positionMs: 12_000,
            durationMs: 0,
            playbackSpeed: 1.0,
            timestampMs: t0
        )
        #expect(PlaybackProgressInterpolator.currentPositionMs(for: liveState, at: tPlus30s) == 42_000)
        #expect(PlaybackProgressInterpolator.progressFraction(for: liveState, at: tPlus30s) == 0.0)

        // Invalid playbackSpeed (NaN / 0 / negative) freezes cleanly
        let nanSpeed = PlaybackProgressInterpolator.currentPositionMs(
            positionMs: 10_000,
            durationMs: 100_000,
            playbackSpeed: .nan,
            isPlaying: true,
            timestampMs: t0,
            at: tPlus30s
        )
        #expect(nanSpeed == 10_000)
    }
}

// MARK: - HTTP Client & Fallback Tests

@Suite("CompanionClient HTTP & Fallback", .serialized)
struct CompanionClientHTTPTests {
    private func makeMockClient(token: String? = "test-secret") async -> CompanionClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)
        return await MainActor.run {
            CompanionClient(host: "192.168.1.100", port: 8766, token: token, session: session)
        }
    }

    @Test("URL builders construct expected artwork and app icon URLs")
    @MainActor
    func urlBuilders() {
        let client = CompanionClient(host: "192.168.1.100", port: 8766, token: "abc")
        #expect(client.artworkURL(hash: "deadbeef")?.absoluteString == "http://192.168.1.100:8766/api/media/artwork?hash=deadbeef")
        #expect(client.appIconURL(packageName: "com.google.android.youtube.tv")?.absoluteString == "http://192.168.1.100:8766/api/apps/com.google.android.youtube.tv/icon")
    }

    @Test("Health, pairing, auth headers, and WS-to-HTTP fallback work end-to-end")
    func httpEndpointsAndFallback() async throws {
        defer { MockURLProtocol.setHandler(nil) }

        let client = await makeMockClient(token: nil)

        MockURLProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            let url = request.url!

            switch path {
            case "/api/health":
                let body = """
                {"ok":true,"version":"1.0.0","deviceName":"TX5","apiLevel":34,"notificationListenerEnabled":true,"accessibilityEnabled":false}
                """
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))

            case "/api/pair/start":
                let body = #"{"challengeId":"chal-1","expiresInSec":60}"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))

            case "/api/pair/confirm":
                let body = #"{"token":"paired-token-xyz","deviceName":"TX5"}"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))

            case "/api/media/seek-relative":
                guard request.value(forHTTPHeaderField: "Authorization") == "Bearer paired-token-xyz" else {
                    return (HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data())
                }
                let body = #"{"ok":true,"handled":true,"targetPositionMs":110000}"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))

            case "/api/media/speed":
                guard request.value(forHTTPHeaderField: "Authorization") == "Bearer paired-token-xyz" else {
                    return (HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data())
                }
                let body = #"{"ok":true,"handled":true}"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))

            case "/api/media/queue-skip":
                guard request.value(forHTTPHeaderField: "Authorization") == "Bearer paired-token-xyz" else {
                    return (HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data())
                }
                let body = #"{"ok":true,"handled":true}"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))

            case "/api/apps":
                guard request.value(forHTTPHeaderField: "Authorization") == "Bearer paired-token-xyz" else {
                    return (HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data())
                }
                let body = #"{"apps":[{"packageName":"com.google.android.youtube.tv","label":"YouTube","iconUrl":"/api/apps/com.google.android.youtube.tv/icon","isPreferred":true}]}"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))

            case "/api/system/volume":
                guard request.value(forHTTPHeaderField: "Authorization") == "Bearer paired-token-xyz" else {
                    return (HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data())
                }
                if request.httpMethod == "GET" {
                    let body = #"{"ok":true,"volume":14,"maxVolume":25,"muted":false}"#
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
                }
                if request.httpMethod == "POST" {
                    let bodyData: Data? = {
                        if let direct = request.httpBody { return direct }
                        guard let stream = request.httpBodyStream else { return nil }
                        stream.open()
                        defer { stream.close() }
                        var data = Data()
                        var buffer = [UInt8](repeating: 0, count: 1024)
                        while stream.hasBytesAvailable {
                            let read = stream.read(&buffer, maxLength: buffer.count)
                            if read > 0 {
                                data.append(buffer, count: read)
                            } else {
                                break
                            }
                        }
                        return data
                    }()
                    let action = bodyData
                        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }?["action"]
                    switch action {
                    case "up":
                        let body = #"{"ok":true,"volume":15,"maxVolume":25,"muted":false}"#
                        return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
                    case "down":
                        let body = #"{"ok":true,"volume":13,"maxVolume":25,"muted":false}"#
                        return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
                    case "mute_toggle":
                        let body = #"{"ok":true,"volume":0,"maxVolume":25,"muted":true}"#
                        return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
                    default:
                        let body = #"{"error":"invalid_volume_action"}"#
                        return (HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
                    }
                }
                return (HTTPURLResponse(url: url, statusCode: 405, httpVersion: nil, headerFields: nil)!, Data())

            case "/api/system/power-mode":
                guard request.value(forHTTPHeaderField: "Authorization") == "Bearer paired-token-xyz" else {
                    return (HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data())
                }
                if request.httpMethod == "GET" {
                    let body = #"{"ok":true,"mode":"tv_cec","cecAutoDeviceOff":true,"cecOneTouchPlay":true,"canModify":true}"#
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
                }
                if request.httpMethod == "POST" {
                    let bodyData: Data? = {
                        if let direct = request.httpBody { return direct }
                        guard let stream = request.httpBodyStream else { return nil }
                        stream.open()
                        defer { stream.close() }
                        var data = Data()
                        var buffer = [UInt8](repeating: 0, count: 1024)
                        while stream.hasBytesAvailable {
                            let read = stream.read(&buffer, maxLength: buffer.count)
                            if read > 0 {
                                data.append(buffer, count: read)
                            } else {
                                break
                            }
                        }
                        return data
                    }()
                    let mode = bodyData
                        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }?["mode"]
                    switch mode {
                    case "tv_cec":
                        let body = #"{"ok":true,"mode":"tv_cec","cecAutoDeviceOff":true,"cecOneTouchPlay":true,"canModify":true}"#
                        return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
                    case "box_only":
                        let body = #"{"ok":true,"mode":"box_only","cecAutoDeviceOff":false,"cecOneTouchPlay":true,"canModify":true}"#
                        return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
                    default:
                        let body = #"{"error":"invalid_power_mode"}"#
                        return (HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
                    }
                }
                return (HTTPURLResponse(url: url, statusCode: 405, httpVersion: nil, headerFields: nil)!, Data())

            default:
                return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
            }
        }

        let health = try await client.health()
        #expect(health.ok)
        #expect(health.deviceName == "TX5")
        #expect(health.apiLevel == 34)

        let start = try await client.startPairing(clientName: "Orchard Remote")
        #expect(start.challengeId == "chal-1")
        #expect(start.expiresInSec == 60)

        let confirm = try await client.confirmPairing(challengeId: start.challengeId, code: "123456")
        #expect(confirm.token == "paired-token-xyz")
        #expect(await client.token == "paired-token-xyz")

        let apps = try await client.fetchApps()
        #expect(apps.count == 1)
        #expect(apps[0].packageName == "com.google.android.youtube.tv")

        let currentVol = try await client.fetchVolume()
        #expect(currentVol == VolumeStatusResponse(ok: true, volume: 14, maxVolume: 25, muted: false))

        let volUp = try await client.adjustVolume(.up)
        #expect(volUp == VolumeStatusResponse(ok: true, volume: 15, maxVolume: 25, muted: false))

        let volDown = try await client.adjustVolume(.down)
        #expect(volDown == VolumeStatusResponse(ok: true, volume: 13, maxVolume: 25, muted: false))

        let volMute = try await client.adjustVolume(.muteToggle)
        #expect(volMute == VolumeStatusResponse(ok: true, volume: 0, maxVolume: 25, muted: true))

        let currentPowerMode = try await client.fetchPowerMode()
        #expect(currentPowerMode == PowerModeStatusResponse(ok: true, mode: .tvCec, cecAutoDeviceOff: true, cecOneTouchPlay: true, canModify: true))

        let boxOnlyPowerMode = try await client.setPowerMode(.boxOnly)
        #expect(boxOnlyPowerMode == PowerModeStatusResponse(ok: true, mode: .boxOnly, cecAutoDeviceOff: false, cecOneTouchPlay: true, canModify: true))

        let tvCecPowerMode = try await client.setPowerMode(.tvCec)
        #expect(tvCecPowerMode == PowerModeStatusResponse(ok: true, mode: .tvCec, cecAutoDeviceOff: true, cecOneTouchPlay: true, canModify: true))

        // WebSocket is disconnected -> sendCommandWithFallback must fall back to HTTP endpoints
        let seekResp = try await client.fastSeekRelative(deltaMs: -10_000)
        #expect(seekResp.ok)
        #expect(seekResp.handled == true)
        #expect(seekResp.targetPositionMs == 110_000)

        let speedResp = try await client.fastSetPlaybackSpeed(1.5)
        #expect(speedResp.ok)
        #expect(speedResp.handled == true)

        let queueSkipResp = try await client.fastSkipToQueueItem(123)
        #expect(queueSkipResp.ok)
        #expect(queueSkipResp.handled == true)
    }

    @Test("confirmPairing maps HTTP 401 to CompanionError.invalidOrExpiredCode")
    func confirmPairingInvalidCode() async {
        defer { MockURLProtocol.setHandler(nil) }
        let client = await makeMockClient(token: nil)

        MockURLProtocol.setHandler { request in
            let body = #"{"error":"invalid_or_expired_code"}"#
            return (HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }

        await #expect(throws: CompanionError.invalidOrExpiredCode) {
            _ = try await client.confirmPairing(challengeId: "chal-1", code: "000000")
        }
    }

    @Test("WebSocket keepalive adapts interval to foreground/background and detects pong timeout")
    @MainActor
    func webSocketKeepalivePolicy() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Foreground active: sleeps remaining time until 3s idle, then triggers ping.
        let fgSleep = CompanionClient.evaluateKeepalive(
            isForegroundActive: true,
            lastSentAt: t0,
            lastReceivedAt: t0,
            pendingPingSentAt: nil,
            now: t0.addingTimeInterval(1.0)
        )
        #expect(fgSleep == .sleep(2.0))

        let fgPing = CompanionClient.evaluateKeepalive(
            isForegroundActive: true,
            lastSentAt: t0,
            lastReceivedAt: t0,
            pendingPingSentAt: nil,
            now: t0.addingTimeInterval(3.0)
        )
        #expect(fgPing == .sendPing)

        // Background: relaxes cadence to 15s so idle background sessions do not chatter.
        let bgSleep = CompanionClient.evaluateKeepalive(
            isForegroundActive: false,
            lastSentAt: t0,
            lastReceivedAt: t0,
            pendingPingSentAt: nil,
            now: t0.addingTimeInterval(5.0)
        )
        #expect(bgSleep == .sleep(10.0))

        // Pending ping waits for pong timeout, then reports timedOut when unanswered.
        let waitingForPong = CompanionClient.evaluateKeepalive(
            isForegroundActive: true,
            lastSentAt: t0,
            lastReceivedAt: t0,
            pendingPingSentAt: t0,
            now: t0.addingTimeInterval(1.0)
        )
        #expect(waitingForPong == .sleep(2.0))

        let pongTimedOut = CompanionClient.evaluateKeepalive(
            isForegroundActive: true,
            lastSentAt: t0,
            lastReceivedAt: t0,
            pendingPingSentAt: t0,
            now: t0.addingTimeInterval(3.0)
        )
        #expect(pongTimedOut == .timedOut)
    }
}

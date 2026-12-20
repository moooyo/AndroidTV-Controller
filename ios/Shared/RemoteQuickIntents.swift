import ActivityKit
import AppIntents
import CompanionClient
import Foundation

// MARK: - Shared Extension Command Helper

private enum QuickIntentRunner {
    private static let commandTimeout: TimeInterval = 3.5

    // Shared URLSession reuses LAN HTTP keep-alive connections across rapid Lock Screen / Control Center taps
    // and avoids leaking a fresh URLSession per AppIntent invocation.
    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = commandTimeout
        config.timeoutIntervalForResource = max(commandTimeout * 2, 7.0)
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    @MainActor
    static func makeCompanionClient() -> CompanionClient? {
        guard let profile = SharedProfileReader.load(),
              let token = profile.companionToken,
              !token.isEmpty else {
            return nil
        }
        return CompanionClient(
            host: profile.host,
            port: profile.companionPort,
            token: token,
            timeoutInterval: commandTimeout,
            session: sharedSession
        )
    }

    /// Updates all active Live Activities while advancing playback position first if the caller
    /// only mutates volume/mute, preventing timeline rewind glitches.
    static func updateActivities(
        preservesPlaybackClock: Bool = true,
        transform: @Sendable (inout OrchardRemoteAttributes.ContentState, Date) -> Void
    ) async {
        let activities = Activity<OrchardRemoteAttributes>.activities
        guard !activities.isEmpty else { return }

        let now = Date()
        for activity in activities {
            var next = activity.content.state
            if preservesPlaybackClock {
                next.positionMs = next.projectedPositionMs(at: now)
            }
            transform(&next, now)
            next.updatedAt = now
            let content = ActivityContent(state: next, staleDate: now.addingTimeInterval(600))
            await activity.update(content)
        }
    }
}

// MARK: - Play / Pause Intent

public struct TVPlayPauseIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Play or Pause TV"
    public static let description = IntentDescription("Toggle media playback on the paired Android TV.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        enum Outcome: Sendable {
            case synced(NowPlayingState)
            case toggledWithoutState
            case unavailable
        }

        let result: Outcome = await Task { @MainActor in
            guard let client = QuickIntentRunner.makeCompanionClient() else {
                return Outcome.unavailable
            }
            do {
                _ = try await client.mediaAction(.toggle)
                if let state = try? await client.fetchState() {
                    return .synced(state)
                }
                return .toggledWithoutState
            } catch {
                return .unavailable
            }
        }.value

        switch result {
        case .synced(let fresh):
            await QuickIntentRunner.updateActivities(preservesPlaybackClock: false) { state, _ in
                state.tierRaw = fresh.tier.rawValue
                state.appName = fresh.appName
                state.title = fresh.title
                state.isPlaying = fresh.isPlaying
                state.isLive = fresh.isLive
                state.canSeek = fresh.canSeek
                state.positionMs = fresh.positionMs
                state.durationMs = fresh.durationMs
                state.playbackSpeed = fresh.playbackSpeed
            }
        case .toggledWithoutState:
            await QuickIntentRunner.updateActivities(preservesPlaybackClock: true) { state, _ in
                state.isPlaying.toggle()
            }
        case .unavailable:
            break
        }

        return .result()
    }
}

// MARK: - Relative Skip Intent (-10s / +10s)

public struct TVSkipIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Skip TV Playback"
    public static let description = IntentDescription("Jump backward or forward by a number of seconds on the paired Android TV.")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Seconds")
    public var seconds: Int

    public init() {
        self.seconds = 10
    }

    public init(seconds: Int) {
        self.seconds = seconds
    }

    public func perform() async throws -> some IntentResult {
        let deltaMs = Int64(seconds) * 1000

        let response: CompanionActionResponse? = await Task { @MainActor in
            guard let client = QuickIntentRunner.makeCompanionClient() else {
                return nil
            }
            return try? await client.seekRelative(deltaMs: deltaMs)
        }.value

        if let response, response.handled ?? response.ok {
            await QuickIntentRunner.updateActivities(preservesPlaybackClock: true) { state, _ in
                if let targetMs = response.targetPositionMs {
                    state.positionMs = max(0, targetMs)
                } else if state.hasDeterminateProgress {
                    state.positionMs = max(0, min(state.durationMs, state.positionMs + deltaMs))
                }
            }
        }

        return .result()
    }
}

// MARK: - Mute Intent

public struct TVMuteIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Mute TV"
    public static let description = IntentDescription("Toggle audio mute on the paired Android TV.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        let volumeStatus: VolumeStatusResponse? = await Task { @MainActor in
            guard let client = QuickIntentRunner.makeCompanionClient() else {
                return nil
            }
            return try? await client.adjustVolume(.muteToggle)
        }.value

        if let volumeStatus {
            await QuickIntentRunner.updateActivities(preservesPlaybackClock: true) { state, _ in
                state.volumeLevel = volumeStatus.volume
                state.volumeMax = max(1, volumeStatus.maxVolume)
                state.isMuted = volumeStatus.muted
            }
        }

        return .result()
    }
}

// MARK: - Volume Step Intent (-1 / +1)

public struct TVVolumeStepIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Adjust TV Volume"
    public static let description = IntentDescription("Raise or lower volume on the paired Android TV.")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Delta")
    public var delta: Int

    public init() {
        self.delta = 1
    }

    public init(delta: Int) {
        self.delta = delta
    }

    public func perform() async throws -> some IntentResult {
        let action: CompanionVolumeAction = delta >= 0 ? .up : .down

        let volumeStatus: VolumeStatusResponse? = await Task { @MainActor in
            guard let client = QuickIntentRunner.makeCompanionClient() else {
                return nil
            }
            return try? await client.adjustVolume(action)
        }.value

        if let volumeStatus {
            await QuickIntentRunner.updateActivities(preservesPlaybackClock: true) { state, _ in
                state.volumeLevel = volumeStatus.volume
                state.volumeMax = max(1, volumeStatus.maxVolume)
                state.isMuted = volumeStatus.muted
            }
        }

        return .result()
    }
}

// MARK: - Open Main App Intent (Control Center)

public struct OpenOrchardRemoteIntent: AppIntent {
    public static let title: LocalizedStringResource = "Open AndroidTV Remote"
    public static let description = IntentDescription("Launch AndroidTV Remote to control your Android TV.")
    public static let openAppWhenRun: Bool = true

    public init() {}

    public func perform() async throws -> some IntentResult {
        return .result()
    }
}

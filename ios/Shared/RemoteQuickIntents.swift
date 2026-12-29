import ActivityKit
import AppIntents
import CompanionClient
import Foundation
import WidgetKit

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

    static func reloadControls(kinds: [String]) {
        for kind in kinds {
            ControlCenter.shared.reloadControls(ofKind: kind)
        }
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

    static func performPlaybackAction(
        _ action: CompanionMediaAction,
        expectedPlaying: Bool?
    ) async {
        enum Outcome: Sendable {
            case synced(NowPlayingState)
            case toggledWithoutState(Bool?)
            case unavailable
        }

        let result: Outcome = await Task { @MainActor in
            guard let client = QuickIntentRunner.makeCompanionClient() else {
                return Outcome.unavailable
            }
            do {
                let response = try await client.mediaAction(action)
                if response.handled ?? response.ok {
                    // Allow Android's MediaSession callback a brief window to publish the new PlaybackState.
                    try? await Task.sleep(for: .milliseconds(120))
                }
                if var state = try? await client.fetchState() {
                    if let expectedPlaying,
                       (response.handled ?? response.ok),
                       state.tier != .idle,
                       state.isPlaying != expectedPlaying {
                        try? await Task.sleep(for: .milliseconds(150))
                        if let settled = try? await client.fetchState() {
                            state = settled
                        }
                    }
                    return .synced(state)
                }
                return .toggledWithoutState(expectedPlaying)
            } catch {
                return .unavailable
            }
        }.value

        switch result {
        case .synced(let fresh):
            let activePlaying = fresh.tier != .idle && fresh.isPlaying
            SharedControlSnapshotStore.updatePlayback(
                isPlaying: activePlaying,
                appName: fresh.appName,
                title: fresh.title
            )
            let resolvedArtworkFile: String?
            if let hash = fresh.artworkHash, !hash.isEmpty {
                resolvedArtworkFile = SharedLiveActivityArtworkStore.existingFileName(for: hash)
            } else {
                resolvedArtworkFile = nil
            }
            await updateActivities(preservesPlaybackClock: false) { state, _ in
                state.tierRaw = fresh.tier.rawValue
                state.appName = fresh.appName
                state.title = fresh.title
                if fresh.artworkHash == nil || fresh.artworkHash?.isEmpty == true {
                    state.artworkFileName = nil
                } else if let resolvedArtworkFile {
                    state.artworkFileName = resolvedArtworkFile
                }
                state.isPlaying = fresh.isPlaying
                state.isLive = fresh.isLive
                state.canSeek = fresh.canSeek
                state.positionMs = fresh.positionMs
                state.durationMs = fresh.durationMs
                state.playbackSpeed = fresh.playbackSpeed
            }
            reloadControls(kinds: [ControlWidgetKinds.playPause])
        case .toggledWithoutState(let expected):
            let previous = SharedControlSnapshotStore.load()
            let nextPlaying = expected ?? !previous.isPlaying
            SharedControlSnapshotStore.updatePlayback(
                isPlaying: nextPlaying,
                appName: previous.appName,
                title: previous.title
            )
            await updateActivities(preservesPlaybackClock: true) { state, _ in
                state.isPlaying = expected ?? !state.isPlaying
            }
            reloadControls(kinds: [ControlWidgetKinds.playPause])
        case .unavailable:
            break
        }
    }

    static func performMute(targetMuted: Bool?) async {
        let volumeStatus: VolumeStatusResponse? = await Task { @MainActor in
            guard let client = QuickIntentRunner.makeCompanionClient() else {
                return nil
            }
            if let targetMuted {
                if let current = try? await client.fetchVolume(), current.muted == targetMuted {
                    return current
                }
            }
            return try? await client.adjustVolume(.muteToggle)
        }.value

        if let volumeStatus {
            SharedControlSnapshotStore.updateVolume(
                volume: volumeStatus.volume,
                maxVolume: volumeStatus.maxVolume,
                isMuted: volumeStatus.muted
            )
            await updateActivities(preservesPlaybackClock: true) { state, _ in
                state.volumeLevel = volumeStatus.volume
                state.volumeMax = max(1, volumeStatus.maxVolume)
                state.isMuted = volumeStatus.muted
            }
            reloadControls(kinds: ControlWidgetKinds.volumeKinds)
        }
    }
}

// MARK: - Play / Pause Intents

public struct TVPlayPauseIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Play or Pause TV"
    public static let description = IntentDescription("Toggle media playback on the paired Android TV.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        await QuickIntentRunner.performPlaybackAction(.toggle, expectedPlaying: nil)
        return .result()
    }
}

public struct TVSetPlaybackIntent: SetValueIntent, LiveActivityIntent {
    public static let title: LocalizedStringResource = "Set TV Playback"
    public static let description = IntentDescription("Play or pause media on the paired Android TV.")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Playing")
    public var value: Bool

    public init() {
        self.value = false
    }

    public init(value: Bool) {
        self.value = value
    }

    public func perform() async throws -> some IntentResult {
        await QuickIntentRunner.performPlaybackAction(value ? .play : .pause, expectedPlaying: value)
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

// MARK: - Mute Intents

public struct TVMuteIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Mute TV"
    public static let description = IntentDescription("Toggle audio mute on the paired Android TV.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        await QuickIntentRunner.performMute(targetMuted: nil)
        return .result()
    }
}

public struct TVSetMuteIntent: SetValueIntent, LiveActivityIntent {
    public static let title: LocalizedStringResource = "Set TV Mute"
    public static let description = IntentDescription("Mute or unmute audio on the paired Android TV.")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Muted")
    public var value: Bool

    public init() {
        self.value = false
    }

    public init(value: Bool) {
        self.value = value
    }

    public func perform() async throws -> some IntentResult {
        await QuickIntentRunner.performMute(targetMuted: value)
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
            SharedControlSnapshotStore.updateVolume(
                volume: volumeStatus.volume,
                maxVolume: volumeStatus.maxVolume,
                isMuted: volumeStatus.muted
            )
            await QuickIntentRunner.updateActivities(preservesPlaybackClock: true) { state, _ in
                state.volumeLevel = volumeStatus.volume
                state.volumeMax = max(1, volumeStatus.maxVolume)
                state.isMuted = volumeStatus.muted
            }
            QuickIntentRunner.reloadControls(kinds: ControlWidgetKinds.volumeKinds)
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

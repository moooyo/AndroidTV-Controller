import AppIntents
import CompanionClient
import SwiftUI
import WidgetKit

// MARK: - Control Center State Models & Coalesced Fetcher

struct TVPlaybackControlState: Sendable {
    let isPlaying: Bool
    let appName: String?
    let title: String?
    let isReachable: Bool

    static let preview = TVPlaybackControlState(
        isPlaying: true,
        appName: "YouTube",
        title: nil,
        isReachable: true
    )

    static let offline = TVPlaybackControlState(
        isPlaying: false,
        appName: nil,
        title: nil,
        isReachable: false
    )

    var toggleTitle: String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let appName = appName?.trimmingCharacters(in: .whitespacesAndNewlines), !appName.isEmpty {
            return appName
        }
        return String(localized: "TV Play/Pause")
    }

    func statusText(isPlaying: Bool) -> String {
        guard isReachable else {
            return String(localized: "Offline")
        }
        return isPlaying ? String(localized: "Playing") : String(localized: "Paused")
    }
}

struct TVVolumeControlState: Sendable {
    let volume: Int?
    let maxVolume: Int
    let isMuted: Bool
    let isReachable: Bool

    static let preview = TVVolumeControlState(
        volume: 12,
        maxVolume: 25,
        isMuted: false,
        isReachable: true
    )

    static let offline = TVVolumeControlState(
        volume: nil,
        maxVolume: 25,
        isMuted: false,
        isReachable: false
    )

    func muteStatusText(isMuted: Bool) -> String {
        guard isReachable else {
            return String(localized: "Offline")
        }
        if isMuted {
            return String(localized: "Muted")
        }
        if let volume {
            return "\(volume) / \(max(1, maxVolume))"
        }
        return String(localized: "Sound On")
    }

    var volumeButtonSubtitle: String {
        guard isReachable else {
            return String(localized: "Offline")
        }
        if isMuted {
            return String(localized: "Muted")
        }
        if let volume {
            return "\(volume) / \(max(1, maxVolume))"
        }
        return "TV"
    }
}

/// Coalesces parallel Control Center value queries and serves fresh App Group snapshots
/// immediately while capping live LAN refreshes to a short timeout so offline states never stall UI.
actor ControlCenterSnapshotFetcher {
    static let shared = ControlCenterSnapshotFetcher()

    private static let freshTTLSeconds: TimeInterval = 2.5
    private static let requestTimeoutSeconds: TimeInterval = 0.85

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = ControlCenterSnapshotFetcher.requestTimeoutSeconds
        config.timeoutIntervalForResource = 1.1
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private var inFlightPlayback: Task<TVPlaybackControlState, Never>?
    private var inFlightVolume: Task<TVVolumeControlState, Never>?

    func fetchPlayback() async -> TVPlaybackControlState {
        let now = Date()
        let cached = SharedControlSnapshotStore.load()
        if let updatedAt = cached.playbackUpdatedAt,
           now.timeIntervalSince(updatedAt) <= Self.freshTTLSeconds {
            return TVPlaybackControlState(
                isPlaying: cached.isPlaying,
                appName: cached.appName,
                title: cached.title,
                isReachable: true
            )
        }

        if let existing = inFlightPlayback {
            return await existing.value
        }

        let session = self.session
        let task = Task<TVPlaybackControlState, Never> {
            guard let profile = SharedProfileReader.load(),
                  let token = profile.companionToken,
                  !token.isEmpty else {
                return .offline
            }
            let state: NowPlayingState? = await Task { @MainActor in
                let client = CompanionClient(
                    host: profile.host,
                    port: profile.companionPort,
                    token: token,
                    timeoutInterval: ControlCenterSnapshotFetcher.requestTimeoutSeconds,
                    session: session
                )
                return try? await client.fetchState()
            }.value

            guard let state else {
                return .offline
            }
            let activePlaying = state.tier != .idle && state.isPlaying
            SharedControlSnapshotStore.updatePlayback(
                isPlaying: activePlaying,
                appName: state.appName,
                title: state.title
            )
            return TVPlaybackControlState(
                isPlaying: activePlaying,
                appName: state.appName,
                title: state.title,
                isReachable: true
            )
        }
        inFlightPlayback = task
        let result = await task.value
        inFlightPlayback = nil
        return result
    }

    func fetchVolume() async -> TVVolumeControlState {
        let now = Date()
        let cached = SharedControlSnapshotStore.load()
        if let updatedAt = cached.volumeUpdatedAt,
           now.timeIntervalSince(updatedAt) <= Self.freshTTLSeconds {
            return TVVolumeControlState(
                volume: cached.volume,
                maxVolume: cached.maxVolume,
                isMuted: cached.isMuted,
                isReachable: true
            )
        }

        if let existing = inFlightVolume {
            return await existing.value
        }

        let session = self.session
        let task = Task<TVVolumeControlState, Never> {
            guard let profile = SharedProfileReader.load(),
                  let token = profile.companionToken,
                  !token.isEmpty else {
                return .offline
            }
            let status: VolumeStatusResponse? = await Task { @MainActor in
                let client = CompanionClient(
                    host: profile.host,
                    port: profile.companionPort,
                    token: token,
                    timeoutInterval: ControlCenterSnapshotFetcher.requestTimeoutSeconds,
                    session: session
                )
                return try? await client.fetchVolume()
            }.value

            guard let status else {
                return .offline
            }
            SharedControlSnapshotStore.updateVolume(
                volume: status.volume,
                maxVolume: status.maxVolume,
                isMuted: status.muted
            )
            return TVVolumeControlState(
                volume: status.volume,
                maxVolume: max(1, status.maxVolume),
                isMuted: status.muted,
                isReachable: true
            )
        }
        inFlightVolume = task
        let result = await task.value
        inFlightVolume = nil
        return result
    }
}

struct TVPlaybackControlProvider: ControlValueProvider {
    var previewValue: TVPlaybackControlState { .preview }

    func currentValue() async throws -> TVPlaybackControlState {
        await ControlCenterSnapshotFetcher.shared.fetchPlayback()
    }
}

struct TVVolumeControlProvider: ControlValueProvider {
    var previewValue: TVVolumeControlState { .preview }

    func currentValue() async throws -> TVVolumeControlState {
        await ControlCenterSnapshotFetcher.shared.fetchVolume()
    }
}

// MARK: - Control Center Widgets

/// iOS 18 Control Center tile that launches Orchard Remote directly.
struct OpenOrchardRemoteControl: ControlWidget {
    static let kind = ControlWidgetKinds.open

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: OpenOrchardRemoteIntent()) {
                Label("TV Remote", systemImage: "appletvremote.gen4.fill")
            }
        }
        .displayName("TV Remote")
        .description("Open AndroidTV Remote to control your paired Android TV.")
    }
}

/// iOS 18 Control Center toggle reflecting live TV playback state.
struct TVPlayPauseControl: ControlWidget {
    static let kind = ControlWidgetKinds.playPause

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: TVPlaybackControlProvider()) { state in
            ControlWidgetToggle(
                state.toggleTitle,
                isOn: state.isPlaying,
                action: TVSetPlaybackIntent()
            ) { isPlaying in
                Label(
                    state.statusText(isPlaying: isPlaying),
                    systemImage: isPlaying ? "pause.fill" : "play.fill"
                )
            }
        }
        .displayName("TV Play/Pause")
        .description("Toggle media playback on your paired Android TV.")
    }
}

/// iOS 18 Control Center toggle reflecting live TV mute and volume state.
struct TVMuteControl: ControlWidget {
    static let kind = ControlWidgetKinds.mute

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: TVVolumeControlProvider()) { state in
            ControlWidgetToggle(
                "TV Mute",
                isOn: state.isMuted,
                action: TVSetMuteIntent()
            ) { isMuted in
                Label(
                    state.muteStatusText(isMuted: isMuted),
                    systemImage: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
                )
            }
        }
        .displayName("TV Mute")
        .description("Toggle audio mute on your paired Android TV.")
    }
}

/// iOS 18 Control Center tile that increases volume on the paired TV and shows current level.
struct TVVolumeUpControl: ControlWidget {
    static let kind = ControlWidgetKinds.volumeUp

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: TVVolumeControlProvider()) { state in
            ControlWidgetButton("Vol +", action: TVVolumeStepIntent(delta: 1)) { _ in
                Label(state.volumeButtonSubtitle, systemImage: "speaker.plus.fill")
            }
        }
        .displayName("TV Volume +")
        .description("Raise volume on your paired Android TV.")
    }
}

/// iOS 18 Control Center tile that decreases volume on the paired TV and shows current level.
struct TVVolumeDownControl: ControlWidget {
    static let kind = ControlWidgetKinds.volumeDown

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: TVVolumeControlProvider()) { state in
            ControlWidgetButton("Vol -", action: TVVolumeStepIntent(delta: -1)) { _ in
                Label(state.volumeButtonSubtitle, systemImage: "speaker.minus.fill")
            }
        }
        .displayName("TV Volume -")
        .description("Lower volume on your paired Android TV.")
    }
}

import Foundation

// MARK: - Now Playing Models

public enum NowPlayingTier: String, Codable, Sendable, Equatable {
    case session = "session"
    case audioFallback = "audio_fallback"
    case idle = "idle"
}

public struct MediaQueueItem: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64 { queueId }

    public let queueId: Int64
    public let title: String
    public let subtitle: String?

    public init(queueId: Int64, title: String, subtitle: String? = nil) {
        self.queueId = queueId
        self.title = title
        self.subtitle = subtitle
    }
}

public struct MediaCustomAction: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let active: Bool

    public init(id: String, label: String, active: Bool = false) {
        self.id = id
        self.label = label
        self.active = active
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case label
        case active
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.label = try c.decode(String.self, forKey: .label)
        self.active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? false
    }
}

public struct NowPlayingState: Codable, Sendable, Equatable {
    public var tier: NowPlayingTier
    public var packageName: String?
    public var appName: String?
    public var title: String?
    public var subtitle: String?
    public var artworkHash: String?
    public var isPlaying: Bool
    public var positionMs: Int64
    public var bufferedPositionMs: Int64
    public var durationMs: Int64
    public var isLive: Bool
    public var playbackSpeed: Double
    public var canSeek: Bool
    public var canPause: Bool
    public var canSkipNext: Bool
    public var canSkipPrevious: Bool
    public var canSetPlaybackSpeed: Bool
    public var queue: [MediaQueueItem]
    public var customActions: [MediaCustomAction]
    public var timestampMs: Int64

    public static let idle = NowPlayingState(
        tier: .idle,
        packageName: nil,
        appName: nil,
        title: nil,
        subtitle: nil,
        artworkHash: nil,
        isPlaying: false,
        positionMs: 0,
        bufferedPositionMs: 0,
        durationMs: 0,
        isLive: false,
        playbackSpeed: 1.0,
        canSeek: false,
        canPause: false,
        canSkipNext: false,
        canSkipPrevious: false,
        canSetPlaybackSpeed: false,
        queue: [],
        customActions: [],
        timestampMs: 0
    )

    public init(
        tier: NowPlayingTier = .idle,
        packageName: String? = nil,
        appName: String? = nil,
        title: String? = nil,
        subtitle: String? = nil,
        artworkHash: String? = nil,
        isPlaying: Bool = false,
        positionMs: Int64 = 0,
        bufferedPositionMs: Int64 = 0,
        durationMs: Int64 = 0,
        isLive: Bool = false,
        playbackSpeed: Double = 1.0,
        canSeek: Bool = false,
        canPause: Bool = false,
        canSkipNext: Bool = false,
        canSkipPrevious: Bool = false,
        canSetPlaybackSpeed: Bool = false,
        queue: [MediaQueueItem] = [],
        customActions: [MediaCustomAction] = [],
        timestampMs: Int64 = 0
    ) {
        self.tier = tier
        self.packageName = packageName
        self.appName = appName
        self.title = title
        self.subtitle = subtitle
        self.artworkHash = artworkHash
        self.isPlaying = isPlaying
        self.positionMs = positionMs
        self.bufferedPositionMs = bufferedPositionMs
        self.durationMs = durationMs
        self.isLive = isLive
        self.playbackSpeed = playbackSpeed
        self.canSeek = canSeek
        self.canPause = canPause
        self.canSkipNext = canSkipNext
        self.canSkipPrevious = canSkipPrevious
        self.canSetPlaybackSpeed = canSetPlaybackSpeed
        self.queue = queue
        self.customActions = customActions
        self.timestampMs = timestampMs
    }

    private enum CodingKeys: String, CodingKey {
        case tier
        case packageName
        case appName
        case title
        case subtitle
        case artworkHash
        case isPlaying
        case positionMs
        case bufferedPositionMs
        case durationMs
        case isLive
        case playbackSpeed
        case canSeek
        case canPause
        case canSkipNext
        case canSkipPrevious
        case canSetPlaybackSpeed
        case queue
        case customActions
        case timestampMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.tier = try c.decodeIfPresent(NowPlayingTier.self, forKey: .tier) ?? .idle
        self.packageName = try c.decodeIfPresent(String.self, forKey: .packageName)
        self.appName = try c.decodeIfPresent(String.self, forKey: .appName)
        self.title = try c.decodeIfPresent(String.self, forKey: .title)
        self.subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        self.artworkHash = try c.decodeIfPresent(String.self, forKey: .artworkHash)
        self.isPlaying = try c.decodeIfPresent(Bool.self, forKey: .isPlaying) ?? false
        self.positionMs = try c.decodeIfPresent(Int64.self, forKey: .positionMs) ?? 0
        self.bufferedPositionMs = try c.decodeIfPresent(Int64.self, forKey: .bufferedPositionMs) ?? 0
        self.durationMs = try c.decodeIfPresent(Int64.self, forKey: .durationMs) ?? 0
        self.isLive = try c.decodeIfPresent(Bool.self, forKey: .isLive) ?? false
        self.playbackSpeed = try c.decodeIfPresent(Double.self, forKey: .playbackSpeed) ?? 1.0
        self.canSeek = try c.decodeIfPresent(Bool.self, forKey: .canSeek) ?? false
        self.canPause = try c.decodeIfPresent(Bool.self, forKey: .canPause) ?? false
        self.canSkipNext = try c.decodeIfPresent(Bool.self, forKey: .canSkipNext) ?? false
        self.canSkipPrevious = try c.decodeIfPresent(Bool.self, forKey: .canSkipPrevious) ?? false
        self.canSetPlaybackSpeed = try c.decodeIfPresent(Bool.self, forKey: .canSetPlaybackSpeed) ?? false
        self.queue = try c.decodeIfPresent([MediaQueueItem].self, forKey: .queue) ?? []
        self.customActions = try c.decodeIfPresent([MediaCustomAction].self, forKey: .customActions) ?? []
        self.timestampMs = try c.decodeIfPresent(Int64.self, forKey: .timestampMs) ?? 0
    }
}

// MARK: - HTTP API Models

public struct CompanionHealth: Codable, Sendable, Equatable {
    public let ok: Bool
    public let version: String
    public let deviceName: String
    public let apiLevel: Int
    public let notificationListenerEnabled: Bool
    public let accessibilityEnabled: Bool

    public init(
        ok: Bool,
        version: String,
        deviceName: String,
        apiLevel: Int,
        notificationListenerEnabled: Bool,
        accessibilityEnabled: Bool
    ) {
        self.ok = ok
        self.version = version
        self.deviceName = deviceName
        self.apiLevel = apiLevel
        self.notificationListenerEnabled = notificationListenerEnabled
        self.accessibilityEnabled = accessibilityEnabled
    }
}

public struct TVAppItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String { packageName }

    public let packageName: String
    public let label: String
    public let iconUrl: String
    public let isPreferred: Bool

    public init(packageName: String, label: String, iconUrl: String, isPreferred: Bool) {
        self.packageName = packageName
        self.label = label
        self.iconUrl = iconUrl
        self.isPreferred = isPreferred
    }
}

public struct TVAppsResponse: Codable, Sendable, Equatable {
    public let apps: [TVAppItem]

    public init(apps: [TVAppItem]) {
        self.apps = apps
    }
}

public struct PairStartRequest: Codable, Sendable, Equatable {
    public let clientName: String

    public init(clientName: String) {
        self.clientName = clientName
    }
}

public struct PairStartResponse: Codable, Sendable, Equatable {
    public let challengeId: String
    public let expiresInSec: Int

    public init(challengeId: String, expiresInSec: Int) {
        self.challengeId = challengeId
        self.expiresInSec = expiresInSec
    }
}

public struct PairConfirmRequest: Codable, Sendable, Equatable {
    public let challengeId: String
    public let code: String
    public let clientName: String

    public init(challengeId: String, code: String, clientName: String) {
        self.challengeId = challengeId
        self.code = code
        self.clientName = clientName
    }
}

public struct PairConfirmResponse: Codable, Sendable, Equatable {
    public let token: String
    public let deviceName: String

    public init(token: String, deviceName: String) {
        self.token = token
        self.deviceName = deviceName
    }
}

public struct CompanionActionResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let handled: Bool?
    public let targetPositionMs: Int64?

    public init(ok: Bool, handled: Bool? = nil, targetPositionMs: Int64? = nil) {
        self.ok = ok
        self.handled = handled
        self.targetPositionMs = targetPositionMs
    }
}

public enum CompanionMediaAction: String, Codable, Sendable, Equatable, CaseIterable {
    case play
    case pause
    case toggle
    case next
    case previous
    case fastForward
    case rewind
    case stop
}

public enum CompanionVolumeAction: String, Codable, Sendable {
    case up = "up"
    case down = "down"
    case muteToggle = "mute_toggle"
}

public struct VolumeStatusResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let volume: Int
    public let maxVolume: Int
    public let muted: Bool

    public init(ok: Bool, volume: Int, maxVolume: Int, muted: Bool) {
        self.ok = ok
        self.volume = volume
        self.maxVolume = maxVolume
        self.muted = muted
    }
}

public enum CompanionPowerMode: String, Codable, Sendable, Equatable, CaseIterable {
    case tvCec = "tv_cec"
    case boxOnly = "box_only"
}

public struct PowerModeStatusResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let mode: CompanionPowerMode
    public let cecAutoDeviceOff: Bool
    public let cecOneTouchPlay: Bool
    public let canModify: Bool

    public init(
        ok: Bool,
        mode: CompanionPowerMode,
        cecAutoDeviceOff: Bool,
        cecOneTouchPlay: Bool,
        canModify: Bool
    ) {
        self.ok = ok
        self.mode = mode
        self.cecAutoDeviceOff = cecAutoDeviceOff
        self.cecOneTouchPlay = cecOneTouchPlay
        self.canModify = canModify
    }
}

public enum AudioOutputRoute: String, Codable, Sendable, Equatable {
    case hdmi = "hdmi"
    case bluetooth = "bluetooth"
}

public struct BluetoothAudioDevice: Codable, Sendable, Equatable, Identifiable {
    public var id: String { address }

    public let address: String
    public let name: String
    public let connected: Bool
    public let active: Bool
    public let batteryLevel: Int?

    public init(
        address: String,
        name: String,
        connected: Bool = false,
        active: Bool = false,
        batteryLevel: Int? = nil
    ) {
        self.address = address
        self.name = name
        self.connected = connected
        self.active = active
        self.batteryLevel = batteryLevel
    }
}

public struct AudioOutputState: Codable, Sendable, Equatable {
    public let activeRoute: AudioOutputRoute
    public let activeDeviceAddress: String?
    public let activeDeviceName: String?
    public let activeDeviceBattery: Int?
    public let bluetoothEnabled: Bool
    public let permissionGranted: Bool
    public let accessibilityEnabled: Bool
    public let muteOnDisconnect: Bool
    public let preferredDeviceAddress: String?
    public let preferredDeviceName: String?
    public let autoReconnectEnabled: Bool
    public let autoDisconnectOnSleep: Bool
    public let devices: [BluetoothAudioDevice]
    public let lastDisconnectDeviceName: String?
    public let lastDisconnectAutoMuted: Bool
    public let lastDisconnectTimestampMs: Int64

    public static let hdmiDefault = AudioOutputState()

    public init(
        activeRoute: AudioOutputRoute = .hdmi,
        activeDeviceAddress: String? = nil,
        activeDeviceName: String? = nil,
        activeDeviceBattery: Int? = nil,
        bluetoothEnabled: Bool = false,
        permissionGranted: Bool = false,
        accessibilityEnabled: Bool = false,
        muteOnDisconnect: Bool = true,
        preferredDeviceAddress: String? = nil,
        preferredDeviceName: String? = nil,
        autoReconnectEnabled: Bool = true,
        autoDisconnectOnSleep: Bool = true,
        devices: [BluetoothAudioDevice] = [],
        lastDisconnectDeviceName: String? = nil,
        lastDisconnectAutoMuted: Bool = false,
        lastDisconnectTimestampMs: Int64 = 0
    ) {
        self.activeRoute = activeRoute
        self.activeDeviceAddress = activeDeviceAddress
        self.activeDeviceName = activeDeviceName
        self.activeDeviceBattery = activeDeviceBattery
        self.bluetoothEnabled = bluetoothEnabled
        self.permissionGranted = permissionGranted
        self.accessibilityEnabled = accessibilityEnabled
        self.muteOnDisconnect = muteOnDisconnect
        self.preferredDeviceAddress = preferredDeviceAddress
        self.preferredDeviceName = preferredDeviceName
        self.autoReconnectEnabled = autoReconnectEnabled
        self.autoDisconnectOnSleep = autoDisconnectOnSleep
        self.devices = devices
        self.lastDisconnectDeviceName = lastDisconnectDeviceName
        self.lastDisconnectAutoMuted = lastDisconnectAutoMuted
        self.lastDisconnectTimestampMs = lastDisconnectTimestampMs
    }

    private enum CodingKeys: String, CodingKey {
        case activeRoute
        case activeDeviceAddress
        case activeDeviceName
        case activeDeviceBattery
        case bluetoothEnabled
        case permissionGranted
        case accessibilityEnabled
        case muteOnDisconnect
        case preferredDeviceAddress
        case preferredDeviceName
        case autoReconnectEnabled
        case autoDisconnectOnSleep
        case devices
        case lastDisconnectDeviceName
        case lastDisconnectAutoMuted
        case lastDisconnectTimestampMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.activeRoute = try c.decodeIfPresent(AudioOutputRoute.self, forKey: .activeRoute) ?? .hdmi
        self.activeDeviceAddress = try c.decodeIfPresent(String.self, forKey: .activeDeviceAddress)
        self.activeDeviceName = try c.decodeIfPresent(String.self, forKey: .activeDeviceName)
        self.activeDeviceBattery = try c.decodeIfPresent(Int.self, forKey: .activeDeviceBattery)
        self.bluetoothEnabled = try c.decodeIfPresent(Bool.self, forKey: .bluetoothEnabled) ?? false
        self.permissionGranted = try c.decodeIfPresent(Bool.self, forKey: .permissionGranted) ?? false
        self.accessibilityEnabled = try c.decodeIfPresent(Bool.self, forKey: .accessibilityEnabled) ?? false
        self.muteOnDisconnect = try c.decodeIfPresent(Bool.self, forKey: .muteOnDisconnect) ?? true
        self.preferredDeviceAddress = try c.decodeIfPresent(String.self, forKey: .preferredDeviceAddress)
        self.preferredDeviceName = try c.decodeIfPresent(String.self, forKey: .preferredDeviceName)
        self.autoReconnectEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoReconnectEnabled) ?? true
        self.autoDisconnectOnSleep = try c.decodeIfPresent(Bool.self, forKey: .autoDisconnectOnSleep) ?? true
        self.devices = try c.decodeIfPresent([BluetoothAudioDevice].self, forKey: .devices) ?? []
        self.lastDisconnectDeviceName = try c.decodeIfPresent(String.self, forKey: .lastDisconnectDeviceName)
        self.lastDisconnectAutoMuted = try c.decodeIfPresent(Bool.self, forKey: .lastDisconnectAutoMuted) ?? false
        self.lastDisconnectTimestampMs = try c.decodeIfPresent(Int64.self, forKey: .lastDisconnectTimestampMs) ?? 0
    }
}

public enum CompanionAudioOutputAction: String, Codable, Sendable, Equatable {
    case openOutputDialog = "open_output_dialog"
    case openPairing = "open_pairing"
    case openSettings = "open_settings"
    case connect = "connect"
    case disconnect = "disconnect"
    case switchHdmi = "switch_hdmi"
    case setNightGuard = "set_night_guard"
    case setPreferred = "set_preferred"
    case setAutoPolicy = "set_auto_policy"
    case prepareSleepDisconnect = "prepare_sleep_disconnect"
}

public struct AudioOutputActionResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let handled: Bool
    public let message: String?
    public let state: AudioOutputState

    public init(ok: Bool, handled: Bool, message: String? = nil, state: AudioOutputState) {
        self.ok = ok
        self.handled = handled
        self.message = message
        self.state = state
    }
}

// MARK: - WebSocket Envelopes

public enum CompanionServerEvent: Sendable, Equatable {
    case nowPlaying(NowPlayingState)
    case audioOutput(AudioOutputState)
    case volume(volume: Int, maxVolume: Int, muted: Bool)
    case pong(timestampMs: Int64)
    case unknown(type: String)
}

public struct CompanionServerEnvelope: Codable, Sendable, Equatable {
    public let type: String
    public let payload: NowPlayingState?
    public let audioOutput: AudioOutputState?
    public let timestampMs: Int64?
    public let volume: Int?
    public let maxVolume: Int?
    public let muted: Bool?

    public init(
        type: String,
        payload: NowPlayingState? = nil,
        audioOutput: AudioOutputState? = nil,
        timestampMs: Int64? = nil,
        volume: Int? = nil,
        maxVolume: Int? = nil,
        muted: Bool? = nil
    ) {
        self.type = type
        self.payload = payload
        self.audioOutput = audioOutput
        self.timestampMs = timestampMs
        self.volume = volume
        self.maxVolume = maxVolume
        self.muted = muted
    }

    public var event: CompanionServerEvent {
        switch type {
        case "now_playing":
            if let payload {
                return .nowPlaying(payload)
            }
            return .unknown(type: type)
        case "audio_output":
            if let audioOutput {
                return .audioOutput(audioOutput)
            }
            return .unknown(type: type)
        case "volume":
            if let volume, let maxVolume, let muted {
                return .volume(volume: volume, maxVolume: maxVolume, muted: muted)
            }
            return .unknown(type: type)
        case "pong":
            return .pong(timestampMs: timestampMs ?? 0)
        default:
            return .unknown(type: type)
        }
    }
}

public enum CompanionClientCommand: Sendable, Equatable, Encodable {
    case seek(positionMs: Int64)
    case seekRelative(deltaMs: Int64)
    case mediaAction(CompanionMediaAction)
    case setSpeed(speed: Double)
    case skipQueueItem(queueId: Int64)
    case customAction(action: String)
    case launchApp(packageName: String)
    case setVolume(volume: Int, showUi: Bool = true)
    case ping

    private enum CodingKeys: String, CodingKey {
        case type
        case positionMs
        case deltaMs
        case action
        case speed
        case queueId
        case packageName
        case volume
        case showUi
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .seek(let positionMs):
            try c.encode("seek", forKey: .type)
            try c.encode(positionMs, forKey: .positionMs)
        case .seekRelative(let deltaMs):
            try c.encode("seek_relative", forKey: .type)
            try c.encode(deltaMs, forKey: .deltaMs)
        case .mediaAction(let action):
            try c.encode("media_action", forKey: .type)
            try c.encode(action, forKey: .action)
        case .setSpeed(let speed):
            try c.encode("set_speed", forKey: .type)
            try c.encode(speed, forKey: .speed)
        case .skipQueueItem(let queueId):
            try c.encode("skip_queue_item", forKey: .type)
            try c.encode(queueId, forKey: .queueId)
        case .customAction(let action):
            try c.encode("custom_action", forKey: .type)
            try c.encode(action, forKey: .action)
        case .launchApp(let packageName):
            try c.encode("launch_app", forKey: .type)
            try c.encode(packageName, forKey: .packageName)
        case .setVolume(let volume, let showUi):
            try c.encode("set_volume", forKey: .type)
            try c.encode(volume, forKey: .volume)
            try c.encode(showUi, forKey: .showUi)
        case .ping:
            try c.encode("ping", forKey: .type)
        }
    }
}

// MARK: - Playback Progress Interpolator

/// Pure interpolation helper computing smooth real-time playback position between MediaSession snapshots.
public enum PlaybackProgressInterpolator {
    /// Computes the interpolated playback position in milliseconds at `date`, clamped to `0...durationMs`
    /// when `durationMs > 0` (or `>= 0` for live/unknown-duration streams).
    public static func currentPositionMs(
        positionMs: Int64,
        durationMs: Int64,
        playbackSpeed: Double,
        isPlaying: Bool,
        timestampMs: Int64,
        at date: Date = Date()
    ) -> Int64 {
        let safeBase = max(0, positionMs)

        guard isPlaying, playbackSpeed.isFinite, playbackSpeed > 0 else {
            return clamp(safeBase, durationMs: durationMs)
        }

        let nowMs = date.timeIntervalSince1970 * 1000.0
        let elapsedMs = max(0.0, nowMs - Double(timestampMs))
        let projected = Double(safeBase) + elapsedMs * playbackSpeed

        guard projected.isFinite else {
            return clamp(safeBase, durationMs: durationMs)
        }

        let rounded = Int64(projected.rounded(.towardZero))
        return clamp(rounded, durationMs: durationMs)
    }

    public static func currentPositionMs(for state: NowPlayingState, at date: Date = Date()) -> Int64 {
        currentPositionMs(
            positionMs: state.positionMs,
            durationMs: state.durationMs,
            playbackSpeed: state.playbackSpeed,
            isPlaying: state.isPlaying,
            timestampMs: state.timestampMs,
            at: date
        )
    }

    /// Returns normalized playback progress in `0.0...1.0`, or `0.0` when duration is unknown (`<= 0`).
    public static func progressFraction(for state: NowPlayingState, at date: Date = Date()) -> Double {
        guard state.durationMs > 0 else { return 0.0 }
        let pos = currentPositionMs(for: state, at: date)
        return min(1.0, max(0.0, Double(pos) / Double(state.durationMs)))
    }

    private static func clamp(_ positionMs: Int64, durationMs: Int64) -> Int64 {
        let nonNegative = max(0, positionMs)
        if durationMs > 0 {
            return min(nonNegative, durationMs)
        }
        return nonNegative
    }
}

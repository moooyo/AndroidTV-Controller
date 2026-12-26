import Foundation

public struct PairedTVProfile: Codable, Equatable, Sendable {
    public var host: String
    public var displayName: String
    public var remotePort: UInt16
    public var pairingPort: UInt16
    public var companionPort: UInt16
    public var companionToken: String?
    public var isRemotePaired: Bool

    public init(
        host: String,
        displayName: String = "TX5",
        remotePort: UInt16 = 6466,
        pairingPort: UInt16 = 6467,
        companionPort: UInt16 = 8766,
        companionToken: String? = nil,
        isRemotePaired: Bool = false
    ) {
        self.host = host
        self.displayName = displayName
        self.remotePort = remotePort
        self.pairingPort = pairingPort
        self.companionPort = companionPort
        self.companionToken = companionToken
        self.isRemotePaired = isRemotePaired
    }
}

public enum ControlSurfaceMode: String, Codable, CaseIterable, Sendable {
    case touchpad
    case dpad
}

public enum PowerStandbyMode: String, Codable, CaseIterable, Sendable {
    /// Sleep box and trigger TV standby / wake via HDMI-CEC (default).
    case tvCec = "tv_cec"
    /// Sleep only the Android TV box without sending HDMI-CEC standby to the TV.
    case boxOnly = "box_only"
}

public enum ClipboardCastMode: String, Codable, CaseIterable, Sendable {
    /// Automatically read and cast recognized TV media links on foreground (deduplicated per link).
    case autoCast = "auto_cast"
    /// Recognize TV media links and show a targeted floating pill ("Cast to BV / YouTube / PureLive").
    case smartBanner = "smart_banner"
    /// Disable automatic clipboard scanning; manual casting remains available in App Launcher.
    case off = "off"
}

/// Thread-safe reader for the paired TV profile stored in the shared App Group container.
/// Used by widget extensions and App Intents without requiring main-actor isolation.
public enum SharedProfileReader {
    public static let appGroupID = "group.dev.moooyo.androidtvcontroller"
    public static let pairedProfileKey = "paired_tv_profile_v1"

    public static func load() -> PairedTVProfile? {
        guard let defaults = UserDefaults(suiteName: appGroupID),
              let data = defaults.data(forKey: pairedProfileKey) else {
            return nil
        }
        return try? JSONDecoder().decode(PairedTVProfile.self, from: data)
    }
}

/// Shared settings persisted in App Group UserDefaults so Control Center widgets
/// and Lock Screen Live Activities can access the paired TV endpoint seamlessly.
@MainActor
public final class AppSettingsStore {
    public static let appGroupID = SharedProfileReader.appGroupID

    private enum Keys {
        static let pairedProfile = SharedProfileReader.pairedProfileKey
        static let controlMode = "control_surface_mode_v1"
        static let powerStandbyMode = "power_standby_mode_v1"
        static let hardwareVolumeEnabled = "hardware_volume_enabled_v1"
        static let hapticsEnabled = "haptics_enabled_v1"
        static let liveActivityEnabled = "live_activity_enabled_v1"
        static let clipboardCastMode = "clipboard_cast_mode_v1"
        static let lastAutoCastLink = "last_auto_cast_link_v1"
    }

    private let defaults: UserDefaults

    public init() {
        self.defaults = UserDefaults(suiteName: Self.appGroupID) ?? .standard
    }

    public var pairedProfile: PairedTVProfile? {
        get {
            guard let data = defaults.data(forKey: Keys.pairedProfile) else { return nil }
            return try? JSONDecoder().decode(PairedTVProfile.self, from: data)
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Keys.pairedProfile)
            } else {
                defaults.removeObject(forKey: Keys.pairedProfile)
            }
        }
    }

    public var controlMode: ControlSurfaceMode {
        get {
            guard let raw = defaults.string(forKey: Keys.controlMode),
                  let mode = ControlSurfaceMode(rawValue: raw) else {
                return .touchpad
            }
            return mode
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.controlMode)
        }
    }

    public var powerStandbyMode: PowerStandbyMode {
        get {
            guard let raw = defaults.string(forKey: Keys.powerStandbyMode),
                  let mode = PowerStandbyMode(rawValue: raw) else {
                return .tvCec
            }
            return mode
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.powerStandbyMode)
        }
    }

    public var hardwareVolumeEnabled: Bool {
        get {
            if defaults.object(forKey: Keys.hardwareVolumeEnabled) == nil { return true }
            return defaults.bool(forKey: Keys.hardwareVolumeEnabled)
        }
        set {
            defaults.set(newValue, forKey: Keys.hardwareVolumeEnabled)
        }
    }

    public var hapticsEnabled: Bool {
        get {
            if defaults.object(forKey: Keys.hapticsEnabled) == nil { return true }
            return defaults.bool(forKey: Keys.hapticsEnabled)
        }
        set {
            defaults.set(newValue, forKey: Keys.hapticsEnabled)
        }
    }

    public var liveActivityEnabled: Bool {
        get {
            if defaults.object(forKey: Keys.liveActivityEnabled) == nil { return true }
            return defaults.bool(forKey: Keys.liveActivityEnabled)
        }
        set {
            defaults.set(newValue, forKey: Keys.liveActivityEnabled)
        }
    }

    public var clipboardCastMode: ClipboardCastMode {
        get {
            guard let raw = defaults.string(forKey: Keys.clipboardCastMode),
                  let mode = ClipboardCastMode(rawValue: raw) else {
                return .autoCast
            }
            return mode
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.clipboardCastMode)
        }
    }

    public var lastAutoCastLink: String? {
        get { defaults.string(forKey: Keys.lastAutoCastLink) }
        set {
            if let newValue, !newValue.isEmpty {
                defaults.set(newValue, forKey: Keys.lastAutoCastLink)
            } else {
                defaults.removeObject(forKey: Keys.lastAutoCastLink)
            }
        }
    }
}

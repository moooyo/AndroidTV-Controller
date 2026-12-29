import Foundation
import ImageIO
import os
import UIKit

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

/// Stable Control Center widget identifiers shared across the main app, intents, and widget extension.
public enum ControlWidgetKinds {
    public static let open = "dev.moooyo.androidtvcontroller.control.open"
    public static let playPause = "dev.moooyo.androidtvcontroller.control.playpause"
    public static let mute = "dev.moooyo.androidtvcontroller.control.mute"
    public static let volumeUp = "dev.moooyo.androidtvcontroller.control.volumeup"
    public static let volumeDown = "dev.moooyo.androidtvcontroller.control.volumedown"

    public static let volumeKinds: [String] = [mute, volumeUp, volumeDown]
    public static let dynamicKinds: [String] = [playPause, mute, volumeUp, volumeDown]
}

/// Lightweight playback and volume snapshot persisted in the App Group container so
/// Control Center widgets render instant status updates without blocking on redundant network calls.
public struct SharedControlSnapshot: Codable, Equatable, Sendable {
    public var isPlaying: Bool
    public var appName: String?
    public var title: String?
    public var playbackUpdatedAt: Date?
    public var volume: Int?
    public var maxVolume: Int
    public var isMuted: Bool
    public var volumeUpdatedAt: Date?

    public init(
        isPlaying: Bool = false,
        appName: String? = nil,
        title: String? = nil,
        playbackUpdatedAt: Date? = nil,
        volume: Int? = nil,
        maxVolume: Int = 25,
        isMuted: Bool = false,
        volumeUpdatedAt: Date? = nil
    ) {
        self.isPlaying = isPlaying
        self.appName = appName
        self.title = title
        self.playbackUpdatedAt = playbackUpdatedAt
        self.volume = volume
        self.maxVolume = max(1, maxVolume)
        self.isMuted = isMuted
        self.volumeUpdatedAt = volumeUpdatedAt
    }

    public static let empty = SharedControlSnapshot()
}

/// Thread-safe store for `SharedControlSnapshot` backed by App Group UserDefaults.
public enum SharedControlSnapshotStore {
    private static let key = "shared_control_snapshot_v1"
    private static let lock = OSAllocatedUnfairLock()

    public static func load() -> SharedControlSnapshot {
        lock.withLock {
            loadUnlocked()
        }
    }

    public static func updatePlayback(
        isPlaying: Bool,
        appName: String?,
        title: String?,
        at now: Date = Date()
    ) {
        lock.withLock {
            var snapshot = loadUnlocked()
            snapshot.isPlaying = isPlaying
            snapshot.appName = appName
            snapshot.title = title
            snapshot.playbackUpdatedAt = now
            saveUnlocked(snapshot)
        }
    }

    public static func updateVolume(
        volume: Int,
        maxVolume: Int,
        isMuted: Bool,
        at now: Date = Date()
    ) {
        lock.withLock {
            var snapshot = loadUnlocked()
            snapshot.volume = volume
            snapshot.maxVolume = max(1, maxVolume)
            snapshot.isMuted = isMuted
            snapshot.volumeUpdatedAt = now
            saveUnlocked(snapshot)
        }
    }

    public static func clear() {
        lock.withLock {
            UserDefaults(suiteName: SharedProfileReader.appGroupID)?.removeObject(forKey: key)
        }
    }

    private static func loadUnlocked() -> SharedControlSnapshot {
        guard let defaults = UserDefaults(suiteName: SharedProfileReader.appGroupID),
              let data = defaults.data(forKey: key),
              let snapshot = try? JSONDecoder().decode(SharedControlSnapshot.self, from: data) else {
            return .empty
        }
        return snapshot
    }

    private static func saveUnlocked(_ snapshot: SharedControlSnapshot) {
        guard let defaults = UserDefaults(suiteName: SharedProfileReader.appGroupID),
              let data = try? JSONEncoder().encode(snapshot) else {
            return
        }
        defaults.set(data, forKey: key)
    }
}

/// Manages compact square JPEG media artwork inside the App Group shared container
/// so Dynamic Island and Lock Screen Live Activities stay well within WidgetKit's
/// 4 KB ContentState limit and extension memory budget.
public enum SharedLiveActivityArtworkStore {
    private static let directoryName = "LiveActivityArtwork"
    private static let targetPixelSize: Int = 144
    private static let maxDecodePixelSize: Int = 512
    private static let jpegQuality: CGFloat = 0.82
    private static let lock = OSAllocatedUnfairLock()

    public static func fileName(for hash: String) -> String? {
        let sanitized = hash.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
        guard !sanitized.isEmpty else { return nil }
        return "art_\(String(sanitized.prefix(48))).jpg"
    }

    public static func existingFileName(for hash: String) -> String? {
        guard let name = fileName(for: hash) else { return nil }
        return lock.withLock {
            guard let dir = artworkDirectoryURL(createIfNeeded: false) else { return nil }
            let url = dir.appendingPathComponent(name)
            return FileManager.default.fileExists(atPath: url.path) ? name : nil
        }
    }

    /// Downscales and center-crops raw image bytes into a 144×144 px JPEG in the shared
    /// App Group directory, removing any previous artwork files to keep disk usage bounded.
    public static func save(imageData: Data, hash: String) -> String? {
        guard let name = fileName(for: hash),
              let jpegData = renderSquareJPEG(from: imageData) else {
            return nil
        }
        return lock.withLock {
            guard let dir = artworkDirectoryURL(createIfNeeded: true) else { return nil }
            let targetURL = dir.appendingPathComponent(name)
            do {
                try jpegData.write(to: targetURL, options: .atomic)
                if let entries = try? FileManager.default.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: nil
                ) {
                    for entry in entries where entry.lastPathComponent != name {
                        try? FileManager.default.removeItem(at: entry)
                    }
                }
                return name
            } catch {
                return nil
            }
        }
    }

    public static func loadUIImage(fileName: String?) -> UIImage? {
        guard let fileName,
              !fileName.isEmpty,
              !fileName.contains("/"),
              !fileName.contains(".."),
              let dir = artworkDirectoryURL(createIfNeeded: false) else {
            return nil
        }
        let url = dir.appendingPathComponent(fileName)
        return UIImage(contentsOfFile: url.path)
    }

    public static func clear() {
        lock.withLock {
            guard let dir = artworkDirectoryURL(createIfNeeded: false),
                  let entries = try? FileManager.default.contentsOfDirectory(
                      at: dir,
                      includingPropertiesForKeys: nil
                  ) else {
                return
            }
            for entry in entries {
                try? FileManager.default.removeItem(at: entry)
            }
        }
    }

    private static func artworkDirectoryURL(createIfNeeded: Bool) -> URL? {
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: SharedProfileReader.appGroupID
        ) else {
            return nil
        }
        let dir = container.appendingPathComponent(directoryName, isDirectory: true)
        if createIfNeeded && !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private static func renderSquareJPEG(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }

        // Size decode dimension so the shorter side stays >= targetPixelSize for crisp center-cropping.
        var decodeMax = targetPixelSize
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = props[kCGImagePropertyPixelWidth] as? CGFloat,
           let height = props[kCGImagePropertyPixelHeight] as? CGFloat,
           width > 0, height > 0 {
            let aspect = max(width, height) / min(width, height)
            decodeMax = min(maxDecodePixelSize, max(targetPixelSize, Int(ceil(CGFloat(targetPixelSize) * aspect))))
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceThumbnailMaxPixelSize: decodeMax,
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        let side = CGFloat(targetPixelSize)
        let srcW = CGFloat(decoded.width)
        let srcH = CGFloat(decoded.height)
        guard srcW > 0, srcH > 0 else { return nil }

        let scale = max(side / srcW, side / srcH)
        let drawW = srcW * scale
        let drawH = srcH * scale
        let drawRect = CGRect(
            x: (side - drawW) / 2.0,
            y: (side - drawH) / 2.0,
            width: drawW,
            height: drawH
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        let square = renderer.image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            UIImage(cgImage: decoded).draw(in: drawRect)
        }
        return square.jpegData(compressionQuality: jpegQuality)
    }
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

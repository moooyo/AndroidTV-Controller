import ActivityKit
import Foundation

/// ActivityKit attributes for Orchard Remote's Lock Screen, StandBy, and Dynamic Island Live Activity.
public struct OrchardRemoteAttributes: ActivityAttributes, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public var tierRaw: String
        public var appName: String?
        public var title: String?
        public var artworkFileName: String?
        public var isPlaying: Bool
        public var isLive: Bool
        public var canSeek: Bool
        public var positionMs: Int64
        public var durationMs: Int64
        public var playbackSpeed: Double
        public var volumeLevel: Int
        public var volumeMax: Int
        public var isMuted: Bool
        public var updatedAt: Date

        public init(
            tierRaw: String,
            appName: String? = nil,
            title: String? = nil,
            artworkFileName: String? = nil,
            isPlaying: Bool = false,
            isLive: Bool = false,
            canSeek: Bool = false,
            positionMs: Int64 = 0,
            durationMs: Int64 = 0,
            playbackSpeed: Double = 1.0,
            volumeLevel: Int = 0,
            volumeMax: Int = 25,
            isMuted: Bool = false,
            updatedAt: Date = Date()
        ) {
            self.tierRaw = tierRaw
            self.appName = appName
            self.title = title
            self.artworkFileName = artworkFileName
            self.isPlaying = isPlaying
            self.isLive = isLive
            self.canSeek = canSeek
            self.positionMs = positionMs
            self.durationMs = durationMs
            self.playbackSpeed = playbackSpeed
            self.volumeLevel = volumeLevel
            self.volumeMax = volumeMax
            self.isMuted = isMuted
            self.updatedAt = updatedAt
        }

        public var displayTitle: String {
            if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                return title
            }
            if let appName = appName?.trimmingCharacters(in: .whitespacesAndNewlines), !appName.isEmpty {
                return appName
            }
            return String(localized: "TV Remote")
        }

        public var hasDeterminateProgress: Bool {
            !isLive && tierRaw == "session" && durationMs > 0
        }

        /// Whether ±10s skip buttons should be enabled on Lock Screen / Dynamic Island.
        public var allowsSkipButtons: Bool {
            !isLive && tierRaw == "session" && canSeek
        }

        public var progressFraction: Double {
            guard hasDeterminateProgress else { return 0 }
            let clamped = max(Int64(0), min(positionMs, durationMs))
            return Double(clamped) / Double(durationMs)
        }

        /// Advances `positionMs` to `now` when actively playing so updating volume/mute never jumps the timeline backward.
        public func projectedPositionMs(at now: Date) -> Int64 {
            guard isPlaying, hasDeterminateProgress else { return positionMs }
            let elapsedSeconds = max(0, now.timeIntervalSince(updatedAt))
            let effectiveSpeed = playbackSpeed > 0 ? playbackSpeed : 1.0
            let deltaMs = Int64((elapsedSeconds * effectiveSpeed * 1000.0).rounded())
            return min(durationMs, max(Int64(0), positionMs + deltaMs))
        }

        /// Closed `Date` interval scaled by `playbackSpeed` so WidgetKit's native live timer ticks accurately.
        public var playbackTimerRange: ClosedRange<Date>? {
            guard isPlaying, hasDeterminateProgress else { return nil }
            let effectiveSpeed = playbackSpeed > 0 ? playbackSpeed : 1.0
            let clampedPos = max(Int64(0), min(positionMs, durationMs))
            let elapsedWallSec = Double(clampedPos) / 1000.0 / effectiveSpeed
            let remainingWallSec = Double(durationMs - clampedPos) / 1000.0 / effectiveSpeed
            let start = updatedAt.addingTimeInterval(-elapsedWallSec)
            let end = updatedAt.addingTimeInterval(max(1.0, remainingWallSec))
            guard end > start else { return nil }
            return start...end
        }
    }

    public var deviceName: String

    public init(deviceName: String) {
        self.deviceName = deviceName
    }
}

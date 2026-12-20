import ActivityKit
import CompanionClient
import Foundation

/// Main-app coordinator managing the lifecycle and throttled updates of the
/// Lock Screen / Dynamic Island Live Activity (`OrchardRemoteAttributes`).
@MainActor
final class LiveActivityCoordinator {
    private var currentActivityID: String?
    private var lastPushedState: OrchardRemoteAttributes.ContentState?
    private var lastPushDate: Date = .distantPast
    private var dismissedSessionKey: String?
    private var hasVerifiedEmptyActivities: Bool = false

    var isActive: Bool {
        guard let id = currentActivityID,
              let activity = Activity<OrchardRemoteAttributes>.activities.first(where: { $0.id == id }) else {
            return false
        }
        return activity.activityState == .active || activity.activityState == .stale
    }

    init() {
        let existing = Activity<OrchardRemoteAttributes>.activities
        if let first = existing.first {
            self.currentActivityID = first.id
            self.lastPushedState = first.content.state
            self.hasVerifiedEmptyActivities = false
        } else {
            self.hasVerifiedEmptyActivities = true
        }
        if existing.count > 1 {
            let duplicateIDs = Set(existing.dropFirst().map(\.id))
            Task.detached {
                await Self.endActivities(matching: duplicateIDs)
            }
        }
    }

    func sync(
        enabled: Bool,
        pinned: Bool,
        deviceName: String,
        nowPlaying: NowPlayingState,
        volumeLevel: Int,
        volumeMax: Int,
        isMuted: Bool
    ) {
        if !enabled {
            dismissedSessionKey = nil
            if currentActivityID != nil || !hasVerifiedEmptyActivities {
                endAll()
            }
            return
        }

        let hasActiveMedia = nowPlaying.tier == .session || nowPlaying.tier == .audioFallback
        let shouldBeActive = pinned || hasActiveMedia

        if !shouldBeActive {
            dismissedSessionKey = nil
            // Fast path: skip ActivityKit IPC entirely while idle with no tracked Live Activity.
            if currentActivityID == nil && hasVerifiedEmptyActivities {
                return
            }
            if currentActivityID != nil || !Activity<OrchardRemoteAttributes>.activities.isEmpty {
                endAll()
            } else {
                hasVerifiedEmptyActivities = true
            }
            return
        }

        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            return
        }

        let sessionKey = "\(deviceName)|\(nowPlaying.packageName ?? "")|\(nowPlaying.title ?? "")"
        if pinned {
            dismissedSessionKey = nil
        }

        var activeDeviceName: String?
        if let id = currentActivityID {
            if let existing = Activity<OrchardRemoteAttributes>.activities.first(where: { $0.id == id }) {
                switch existing.activityState {
                case .dismissed:
                    currentActivityID = nil
                    lastPushedState = nil
                    if !pinned {
                        dismissedSessionKey = sessionKey
                        return
                    }
                case .ended:
                    currentActivityID = nil
                    lastPushedState = nil
                case .active, .stale, .pending:
                    activeDeviceName = existing.attributes.deviceName
                @unknown default:
                    activeDeviceName = existing.attributes.deviceName
                }
            } else {
                currentActivityID = nil
                lastPushedState = nil
            }
        }

        if let dismissedSessionKey, dismissedSessionKey == sessionKey, !pinned {
            return
        }
        dismissedSessionKey = nil

        let now = Date()
        let interpolatedPositionMs = PlaybackProgressInterpolator.currentPositionMs(
            for: nowPlaying,
            at: now
        )
        let nextState = OrchardRemoteAttributes.ContentState(
            tierRaw: nowPlaying.tier.rawValue,
            appName: nowPlaying.appName,
            title: nowPlaying.title,
            isPlaying: nowPlaying.isPlaying,
            isLive: nowPlaying.isLive,
            canSeek: nowPlaying.canSeek,
            positionMs: interpolatedPositionMs,
            durationMs: nowPlaying.durationMs,
            playbackSpeed: nowPlaying.playbackSpeed,
            volumeLevel: volumeLevel,
            volumeMax: max(1, volumeMax),
            isMuted: isMuted,
            updatedAt: now
        )

        if let id = currentActivityID, activeDeviceName == deviceName {
            guard shouldPushUpdate(from: lastPushedState, to: nextState, now: now) else {
                return
            }
            lastPushedState = nextState
            lastPushDate = now
            Task.detached {
                await Self.updateActivity(id: id, state: nextState)
            }
        } else {
            if currentActivityID != nil {
                endAll()
            }
            let attributes = OrchardRemoteAttributes(deviceName: deviceName)
            let content = ActivityContent(state: nextState, staleDate: nil)
            if let started = try? Activity<OrchardRemoteAttributes>.request(
                attributes: attributes,
                content: content,
                pushType: nil
            ) {
                currentActivityID = started.id
                lastPushedState = nextState
                lastPushDate = now
                hasVerifiedEmptyActivities = false
            }
        }
    }

    func endAll() {
        currentActivityID = nil
        lastPushedState = nil
        lastPushDate = .distantPast
        hasVerifiedEmptyActivities = true
        guard !Activity<OrchardRemoteAttributes>.activities.isEmpty else { return }
        Task.detached {
            await Self.endActivities(matching: nil)
        }
    }

    // MARK: - Nonisolated ActivityKit Operations (Swift 6 Region-Safe)

    nonisolated private static func updateActivity(
        id: String,
        state: OrchardRemoteAttributes.ContentState
    ) async {
        guard let activity = Activity<OrchardRemoteAttributes>.activities.first(where: { $0.id == id }) else {
            return
        }
        await activity.update(ActivityContent(state: state, staleDate: nil))
    }

    nonisolated private static func endActivities(matching ids: Set<String>?) async {
        for activity in Activity<OrchardRemoteAttributes>.activities {
            if let ids, !ids.contains(activity.id) {
                continue
            }
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    // MARK: - Update Throttling

    private func shouldPushUpdate(
        from previous: OrchardRemoteAttributes.ContentState?,
        to next: OrchardRemoteAttributes.ContentState,
        now: Date
    ) -> Bool {
        guard let previous else { return true }

        // Push immediately whenever user-visible metadata, playback state, or audio state changes.
        if previous.tierRaw != next.tierRaw ||
            previous.appName != next.appName ||
            previous.title != next.title ||
            previous.isPlaying != next.isPlaying ||
            previous.isLive != next.isLive ||
            previous.canSeek != next.canSeek ||
            abs(previous.playbackSpeed - next.playbackSpeed) > 0.05 ||
            previous.durationMs != next.durationMs ||
            previous.volumeLevel != next.volumeLevel ||
            previous.volumeMax != next.volumeMax ||
            previous.isMuted != next.isMuted {
            return true
        }

        // For steady VOD playback, avoid redundant pushes; only sync significant seeks/drift.
        guard next.hasDeterminateProgress else { return false }
        let elapsedSinceLastPush = now.timeIntervalSince(lastPushDate)
        guard elapsedSinceLastPush >= 1.5 else { return false }

        let projectedPreviousMs = previous.projectedPositionMs(at: now)
        let driftMs = abs(next.positionMs - projectedPreviousMs)
        return driftMs >= 3_000
    }
}

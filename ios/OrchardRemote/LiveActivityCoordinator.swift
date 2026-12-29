import ActivityKit
import CompanionClient
import Foundation

/// Main-app coordinator managing the lifecycle and throttled updates of the
/// Lock Screen / Dynamic Island Live Activity (`OrchardRemoteAttributes`).
@MainActor
final class LiveActivityCoordinator {
    private var currentActivityID: String?
    private var currentDeviceName: String?
    private var currentSessionKey: String?
    private var lastPushedState: OrchardRemoteAttributes.ContentState?
    private var lastPushDate: Date = .distantPast
    private var dismissedSessionKey: String?
    private var hasVerifiedEmptyActivities: Bool = false

    // Cached authorization & debounced volume sync to avoid synchronous ActivityKit XPC
    // on the main thread during rapid volume button presses.
    private var cachedActivitiesEnabled: Bool?
    private var lastAuthCheckDate: Date = .distantPast
    private var volumeDebounceTask: Task<Void, Never>?
    private var inFlightUpdateTask: Task<Void, Never>?
    private var authRefreshTask: Task<Void, Never>?
    private var pendingUpdateState: (id: String, state: OrchardRemoteAttributes.ContentState)?

    private static let volumeDebounceNanoseconds: UInt64 = 350_000_000
    private static let authCacheIntervalSeconds: TimeInterval = 5.0

    var isActive: Bool {
        currentActivityID != nil
    }

    init() {
        refreshAuthorizationCache()
    }

    /// Refreshes cached ActivityKit authorization & active activity state off the main thread
    /// so ActivityKit XPC never blocks app launch or foreground resume frames.
    func refreshAuthorizationCache() {
        let trackedID = currentActivityID
        authRefreshTask?.cancel()
        authRefreshTask = Task { @MainActor [weak self] in
            let snapshot = await Task.detached(priority: .utility) {
                Self.captureActivitySnapshot(trackedID: trackedID)
            }.value
            guard !Task.isCancelled, let self else { return }

            self.cachedActivitiesEnabled = snapshot.areActivitiesEnabled
            self.lastAuthCheckDate = Date()

            if let trackedID = self.currentActivityID, trackedID == snapshot.trackedID {
                switch snapshot.trackedState {
                case .dismissed:
                    if let currentSessionKey = self.currentSessionKey {
                        self.dismissedSessionKey = currentSessionKey
                    }
                    self.currentActivityID = nil
                    self.currentDeviceName = nil
                    self.currentSessionKey = nil
                    self.lastPushedState = nil
                case .ended, .missing:
                    self.currentActivityID = nil
                    self.currentDeviceName = nil
                    self.currentSessionKey = nil
                    self.lastPushedState = nil
                case .active(let name):
                    self.currentDeviceName = name
                }
            } else if self.currentActivityID == nil, let first = snapshot.firstActive {
                self.currentActivityID = first.id
                self.currentDeviceName = first.deviceName
                self.lastPushedState = first.state
                self.hasVerifiedEmptyActivities = false
            } else if self.currentActivityID == nil && snapshot.totalCount == 0 {
                self.hasVerifiedEmptyActivities = true
            }

            if !snapshot.duplicateIDs.isEmpty {
                let duplicateIDs = snapshot.duplicateIDs
                Task.detached(priority: .utility) {
                    await Self.endActivities(matching: duplicateIDs)
                }
            }
        }
    }

    func sync(
        enabled: Bool,
        pinned: Bool,
        deviceName: String,
        nowPlaying: NowPlayingState,
        artworkFileName: String? = nil,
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

        let now = Date()
        if cachedActivitiesEnabled == nil {
            cachedActivitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
            lastAuthCheckDate = now
        } else if now.timeIntervalSince(lastAuthCheckDate) >= Self.authCacheIntervalSeconds {
            lastAuthCheckDate = now
            refreshAuthorizationCache()
        }
        guard cachedActivitiesEnabled == true else {
            return
        }

        let sessionKey = "\(deviceName)|\(nowPlaying.packageName ?? "")|\(nowPlaying.title ?? "")"
        if pinned {
            dismissedSessionKey = nil
        }

        if let dismissedSessionKey, dismissedSessionKey == sessionKey, !pinned {
            return
        }
        dismissedSessionKey = nil

        let interpolatedPositionMs = PlaybackProgressInterpolator.currentPositionMs(
            for: nowPlaying,
            at: now
        )
        let nextState = OrchardRemoteAttributes.ContentState(
            tierRaw: nowPlaying.tier.rawValue,
            appName: nowPlaying.appName,
            title: nowPlaying.title,
            artworkFileName: hasActiveMedia ? artworkFileName : nil,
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

        if let id = currentActivityID, currentDeviceName == deviceName {
            currentSessionKey = sessionKey
            switch classifyUpdate(from: lastPushedState, to: nextState, now: now) {
            case .skip:
                return
            case .immediate:
                volumeDebounceTask?.cancel()
                volumeDebounceTask = nil
                commitActivityUpdate(id: id, state: nextState, at: now)
            case .debouncedVolume:
                scheduleDebouncedVolumeUpdate(id: id, state: nextState)
            }
        } else {
            volumeDebounceTask?.cancel()
            volumeDebounceTask = nil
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
                currentDeviceName = deviceName
                currentSessionKey = sessionKey
                lastPushedState = nextState
                lastPushDate = now
                hasVerifiedEmptyActivities = false
            }
        }
    }

    func endAll() {
        volumeDebounceTask?.cancel()
        volumeDebounceTask = nil
        pendingUpdateState = nil
        currentActivityID = nil
        currentDeviceName = nil
        currentSessionKey = nil
        lastPushedState = nil
        lastPushDate = .distantPast
        hasVerifiedEmptyActivities = true
        guard !Activity<OrchardRemoteAttributes>.activities.isEmpty else { return }
        Task.detached {
            await Self.endActivities(matching: nil)
        }
    }

    // MARK: - Debounced & Coalesced Activity Updates

    private func scheduleDebouncedVolumeUpdate(
        id: String,
        state: OrchardRemoteAttributes.ContentState
    ) {
        volumeDebounceTask?.cancel()
        volumeDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.volumeDebounceNanoseconds)
            guard !Task.isCancelled, let self, self.currentActivityID == id else { return }
            self.volumeDebounceTask = nil
            self.commitActivityUpdate(id: id, state: state, at: Date())
        }
    }

    private func commitActivityUpdate(
        id: String,
        state: OrchardRemoteAttributes.ContentState,
        at now: Date
    ) {
        lastPushedState = state
        lastPushDate = now
        pendingUpdateState = (id, state)

        guard inFlightUpdateTask == nil else { return }
        inFlightUpdateTask = Task { @MainActor [weak self] in
            while let self, let next = self.pendingUpdateState {
                self.pendingUpdateState = nil
                let outcome = await Task.detached {
                    await Self.updateActivity(id: next.id, state: next.state)
                }.value
                if outcome == .dismissed && self.currentActivityID == next.id {
                    if let key = self.currentSessionKey {
                        self.dismissedSessionKey = key
                    }
                    self.currentActivityID = nil
                    self.currentDeviceName = nil
                    self.currentSessionKey = nil
                    self.lastPushedState = nil
                } else if outcome == .missingOrEnded && self.currentActivityID == next.id {
                    self.currentActivityID = nil
                    self.currentDeviceName = nil
                    self.currentSessionKey = nil
                    self.lastPushedState = nil
                }
            }
            self?.inFlightUpdateTask = nil
        }
    }

    // MARK: - Nonisolated ActivityKit Operations (Swift 6 Region-Safe)

    private enum UpdateOutcome: Sendable {
        case updated
        case dismissed
        case missingOrEnded
    }

    private enum TrackedSnapshotState: Sendable {
        case active(deviceName: String)
        case dismissed
        case ended
        case missing
    }

    private struct ActivitySnapshot: Sendable {
        let areActivitiesEnabled: Bool
        let trackedID: String?
        let trackedState: TrackedSnapshotState
        let firstActive: (id: String, deviceName: String, state: OrchardRemoteAttributes.ContentState)?
        let duplicateIDs: Set<String>
        let totalCount: Int
    }

    nonisolated private static func captureActivitySnapshot(trackedID: String?) -> ActivitySnapshot {
        let enabled = ActivityAuthorizationInfo().areActivitiesEnabled
        let all = Activity<OrchardRemoteAttributes>.activities
        let trackedState: TrackedSnapshotState
        if let trackedID, let match = all.first(where: { $0.id == trackedID }) {
            switch match.activityState {
            case .dismissed:
                trackedState = .dismissed
            case .ended:
                trackedState = .ended
            default:
                trackedState = .active(deviceName: match.attributes.deviceName)
            }
        } else {
            trackedState = .missing
        }

        let firstActive: (id: String, deviceName: String, state: OrchardRemoteAttributes.ContentState)?
        let duplicateIDs: Set<String>
        if let first = all.first {
            firstActive = (first.id, first.attributes.deviceName, first.content.state)
            duplicateIDs = all.count > 1 ? Set(all.dropFirst().map(\.id)) : []
        } else {
            firstActive = nil
            duplicateIDs = []
        }

        return ActivitySnapshot(
            areActivitiesEnabled: enabled,
            trackedID: trackedID,
            trackedState: trackedState,
            firstActive: firstActive,
            duplicateIDs: duplicateIDs,
            totalCount: all.count
        )
    }

    nonisolated private static func updateActivity(
        id: String,
        state: OrchardRemoteAttributes.ContentState
    ) async -> UpdateOutcome {
        guard let activity = Activity<OrchardRemoteAttributes>.activities.first(where: { $0.id == id }) else {
            return .missingOrEnded
        }
        switch activity.activityState {
        case .dismissed:
            return .dismissed
        case .ended:
            return .missingOrEnded
        default:
            await activity.update(ActivityContent(state: state, staleDate: nil))
            return .updated
        }
    }

    nonisolated private static func endActivities(matching ids: Set<String>?) async {
        for activity in Activity<OrchardRemoteAttributes>.activities {
            if let ids, !ids.contains(activity.id) {
                continue
            }
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    // MARK: - Update Classification & Throttling

    private enum UpdateUrgency {
        case skip
        case debouncedVolume
        case immediate
    }

    private func classifyUpdate(
        from previous: OrchardRemoteAttributes.ContentState?,
        to next: OrchardRemoteAttributes.ContentState,
        now: Date
    ) -> UpdateUrgency {
        guard let previous else { return .immediate }

        // Push immediately whenever user-visible metadata, artwork, playback state, or mute changes.
        if previous.tierRaw != next.tierRaw ||
            previous.appName != next.appName ||
            previous.title != next.title ||
            previous.artworkFileName != next.artworkFileName ||
            previous.isPlaying != next.isPlaying ||
            previous.isLive != next.isLive ||
            previous.canSeek != next.canSeek ||
            abs(previous.playbackSpeed - next.playbackSpeed) > 0.05 ||
            previous.durationMs != next.durationMs ||
            previous.isMuted != next.isMuted {
            return .immediate
        }

        // Coalesce continuous volume steps so rapid button holds push once after settling.
        if previous.volumeLevel != next.volumeLevel || previous.volumeMax != next.volumeMax {
            return .debouncedVolume
        }

        // For steady VOD playback, avoid redundant pushes; only sync significant seeks/drift.
        guard next.hasDeterminateProgress else { return .skip }
        let elapsedSinceLastPush = now.timeIntervalSince(lastPushDate)
        guard elapsedSinceLastPush >= 1.5 else { return .skip }

        let projectedPreviousMs = previous.projectedPositionMs(at: now)
        let driftMs = abs(next.positionMs - projectedPreviousMs)
        return driftMs >= 3_000 ? .immediate : .skip
    }
}

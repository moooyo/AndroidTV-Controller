import ATVRemoteKit
import CompanionClient
import Foundation
import SwiftUI
import UIKit
import WidgetKit

struct PlaybackSurfaceFlags: Equatable, Sendable {
    var isPlayingMedia: Bool = false
    var isLive: Bool = false
    var canSkipPrevious: Bool = false
    var canSkipNext: Bool = false
}

@MainActor
@Observable
final class RemoteViewModel {
    // MARK: - Sub-clients & Stores

    let settings = AppSettingsStore()
    let remoteClient = ATVRemoteClient(connectTimeout: 5.0)
    let discovery = ATVDiscovery()
    let companionDiscovery = CompanionDiscovery()
    let hardwareVolume = HardwareVolumeController()
    let liveActivityCoordinator = LiveActivityCoordinator()

    private var companionClient: CompanionClient?
    private var pairingSession: ATVPairingSession?
    private var clientIdentity: ClientIdentity?

    private struct ControlPlaybackKey: Equatable {
        let isPlaying: Bool
        let appName: String?
        let title: String?
    }

    private struct ControlVolumeKey: Equatable {
        let volume: Int
        let maxVolume: Int
        let isMuted: Bool
    }

    private var lastControlPlaybackKey: ControlPlaybackKey?
    private var lastControlVolumeKey: ControlVolumeKey?
    private var pendingControlReloadKinds: Set<String> = []
    private var controlCenterReloadTask: Task<Void, Never>?

    // MARK: - UI State

    var pairedProfile: PairedTVProfile?
    var controlMode: ControlSurfaceMode = .touchpad {
        didSet { settings.controlMode = controlMode }
    }
    var powerStandbyMode: PowerStandbyMode = .tvCec {
        didSet {
            settings.powerStandbyMode = powerStandbyMode
            lastSyncedPowerMode = nil
            Task { await syncPowerStandbyMode(force: true) }
        }
    }
    var powerModeCanModify: Bool? = nil
    private var lastSyncedPowerMode: PowerStandbyMode?
    var hardwareVolumeEnabled: Bool = true {
        didSet {
            settings.hardwareVolumeEnabled = hardwareVolumeEnabled
            syncHardwareVolumeState()
        }
    }
    var liveActivityEnabled: Bool = true {
        didSet {
            settings.liveActivityEnabled = liveActivityEnabled
            if !liveActivityEnabled {
                isLiveActivityPinned = false
            }
            syncLiveActivity()
        }
    }
    var clipboardCastMode: ClipboardCastMode = .autoCast {
        didSet {
            settings.clipboardCastMode = clipboardCastMode
            if clipboardCastMode == .off {
                pendingClipboardLink = nil
            }
        }
    }
    var isLiveActivityPinned: Bool = false {
        didSet { syncLiveActivity() }
    }

    var isAppPopoverPresented: Bool = false
    var isMediaInfoPresented: Bool = false
    var isDeviceSheetPresented: Bool = false
    var isKeyboardPresented: Bool = false
    var keyboardText: String = ""

    // Smart clipboard TV media recognition & auto-cast (Remote v2 AppLinkFeature)
    var pendingClipboardLink: ExtractedTVAppLink? = nil
    var statusToastMessage: String? = nil
    var statusToastIcon: String = "airplayvideo"
    var isAudioOutputActionInFlight: Bool = false
    @ObservationIgnored private var consumedClipboardChangeCount: Int = -1
    @ObservationIgnored private var clipboardCheckTask: Task<Void, Never>?
    @ObservationIgnored private var statusToastTask: Task<Void, Never>?
    @ObservationIgnored private var pasteboardObserver: NSObjectProtocol?
    @ObservationIgnored private var lastObservedAudioDisconnectMs: Int64 = 0

    // Floating Apple-style side volume HUD & ACK-driven single-flight volume sync
    var showVolumeHUD: Bool = false
    private(set) var volumeHUDStage: VolumeHUDStage = .initial
    private(set) var hudVolumeLevel: Int = 0
    private(set) var hudIsMuted: Bool = false
    private var volumeHUDTask: Task<Void, Never>?
    @ObservationIgnored private var volumeSync = VolumeSyncStateMachine()
    @ObservationIgnored private var volumeInFlightTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var companionVolumeMax: Int = 0
    @ObservationIgnored private var directVolumeTarget: Int?
    @ObservationIgnored private var pendingDirectVolumeTarget: Int?
    @ObservationIgnored private var directVolumeInFlight: Bool = false
    @ObservationIgnored private var directVolumeTask: Task<Void, Never>?
    @ObservationIgnored private var directVolumeGuardUntil: Date = .distantPast
    @ObservationIgnored private var lastHardwareVolumeStepAt: TimeInterval = 0
    @ObservationIgnored private var lastHardwareVolumeDirection: HardwareVolumeController.Direction?

    // Pairing flow state
    var pairingState: PairingState = .idle
    var pairingTargetHost: String?
    var pairingTargetName: String?
    var companionChallengeId: String?
    var pairingErrorMessage: String?

    // Cached images from Tx5Companion
    var appIcons: [String: UIImage] = [:]
    var isLoadingApps: Bool = false
    var currentArtwork: UIImage?
    private var loadedArtworkHash: String?
    private var liveActivityArtworkFileName: String?
    private var artworkLoadTask: Task<Void, Never>?
    private var pendingIconPackages: Set<String> = []
    private var lastAppsRefreshAt: Date = .distantPast
    private var isRefreshingCompanionState: Bool = false
    private var pendingKeyboardAfterSheetDismiss: Bool = false

    // Dedicated short-timeout keep-alive URLSession for LAN TV icons & artwork so stalled sockets
    // never hang for 60s and block retries.
    private static let mediaImageSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 5.0
        config.timeoutIntervalForResource = 10.0
        config.httpMaximumConnectionsPerHost = 4
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    // Focus tracking to avoid reopening keyboard immediately after manual dismiss
    private var dismissedKeyboardForActiveFocus: Bool = false
    private var keyboardOpenedByTVFocus: Bool = false
    private var lastObservedImeShowGeneration: Int = 0
    private var suppressKeyboardAutoOpenUntil: Date = .distantPast
    private var cooldownResetTask: Task<Void, Never>?
    private var observationScheduled: Bool = false
    private var observationGeneration: UInt64 = 0
    private var isAppActive: Bool = true
    @ObservationIgnored private var didEnterBackground: Bool = false
    @ObservationIgnored private var hasHandledInitialActive: Bool = false

    // MARK: - Computed State

    var discoveredDevices: [DiscoveredATVDevice] {
        discovery.devices
    }

    // Coarse playback flags decoupled from high-frequency position/buffer updates so ContentView
    // and TouchpadView do not re-evaluate on every WebSocket now_playing frame.
    private(set) var playbackSurfaceFlags = PlaybackSurfaceFlags()

    #if DEBUG
    var debugNowPlayingOverride: NowPlayingState? {
        didSet { updatePlaybackSurfaceFlags(from: nowPlaying) }
    }
    var debugAppsOverride: [TVAppItem]?
    var debugVolumeMaxOverride: Int?

    func setDebugVolumePreview(
        level: Int,
        maxLevel: Int,
        isMuted: Bool = false,
        stage: VolumeHUDStage = .initial
    ) {
        debugVolumeMaxOverride = maxLevel
        volumeHUDStage = stage
        volumeSync.syncBaseline(level: level, max: maxLevel, muted: isMuted)
        hudVolumeLevel = level
        hudIsMuted = isMuted
        showVolumeHUD = true
    }
    #endif

    var nowPlaying: NowPlayingState {
        #if DEBUG
        if let debugNowPlayingOverride { return debugNowPlayingOverride }
        #endif
        return companionClient?.nowPlaying ?? .idle
    }

    var audioOutput: AudioOutputState {
        companionClient?.audioOutput ?? .hdmiDefault
    }

    var isBluetoothAudioActive: Bool {
        audioOutput.activeRoute == .bluetooth
    }

    var activeAudioDeviceName: String? {
        audioOutput.activeDeviceName
    }

    var tvApps: [TVAppItem] {
        #if DEBUG
        if let debugAppsOverride { return debugAppsOverride }
        #endif
        return companionClient?.apps ?? []
    }

    var isPlayingMedia: Bool {
        playbackSurfaceFlags.isPlayingMedia
    }

    private func updatePlaybackSurfaceFlags(from state: NowPlayingState) {
        let next = PlaybackSurfaceFlags(
            isPlayingMedia: state.tier == .session || state.tier == .audioFallback,
            isLive: state.isLive,
            canSkipPrevious: state.canSkipPrevious,
            canSkipNext: state.canSkipNext
        )
        if playbackSurfaceFlags != next {
            playbackSurfaceFlags = next
        }
    }

    var isRemoteConnected: Bool {
        remoteClient.connectionState == .connected
    }

    var isCompanionConnected: Bool {
        companionClient?.connectionState == .connected
    }

    var deviceDisplayName: String {
        pairedProfile?.displayName ?? String(localized: "Select TV")
    }

    var remoteStatusLabel: String {
        switch remoteClient.connectionState {
        case .connected: return String(localized: "Connected")
        case .connecting: return String(localized: "Connecting…")
        case .reconnecting: return String(localized: "Reconnecting…")
        case .needsPairing: return String(localized: "Needs Pairing")
        case .disconnected: return String(localized: "Offline")
        }
    }

    var volumeLevel: Int { remoteClient.volumeLevel }
    var volumeMax: Int {
        #if DEBUG
        if let debugVolumeMaxOverride { return max(1, debugVolumeMaxOverride) }
        #endif
        return max(1, max(remoteClient.volumeMax, companionVolumeMax))
    }
    var isMuted: Bool { remoteClient.isMuted }

    // MARK: - Initialization

    init() {
        self.controlMode = settings.controlMode
        self.powerStandbyMode = settings.powerStandbyMode
        self.hardwareVolumeEnabled = settings.hardwareVolumeEnabled
        self.liveActivityEnabled = settings.liveActivityEnabled
        self.clipboardCastMode = settings.clipboardCastMode
        self.pairedProfile = settings.pairedProfile
        HapticsEngine.shared.isEnabled = settings.hapticsEnabled

        hardwareVolume.onVolumeStep = { [weak self] direction in
            self?.handleHardwareVolumeStep(direction)
        }
        remoteClient.onVolumeConfirmation = { [weak self] level, maxLevel, muted in
            self?.handleTVVolumeConfirmation(level: level, max: maxLevel, muted: muted)
        }

        remoteClient.setForegroundActive(isAppActive)
        if let profile = pairedProfile {
            connectUsingProfile(profile)
        }
        pasteboardObserver = NotificationCenter.default.addObserver(
            forName: UIPasteboard.changedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshClipboardCastHint()
            }
        }
        startStateObservation()
    }

    // MARK: - Lifecycle

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            let returningFromBackground = didEnterBackground
            let isInitialLaunch = !hasHandledInitialActive
            didEnterBackground = false
            hasHandledInitialActive = true
            isAppActive = true
            remoteClient.setForegroundActive(true)
            companionClient?.setForegroundActive(true)
            HapticsEngine.shared.prepare()
            liveActivityCoordinator.refreshAuthorizationCache()
            syncHardwareVolumeState()
            reconnectAll(fromBackground: returningFromBackground)
            if returningFromBackground || isInitialLaunch {
                refreshClipboardCastHint(delayNanoseconds: 120_000_000)
            }
            reconcileObservedState()
        case .inactive:
            isAppActive = false
            remoteClient.setForegroundActive(false)
            companionClient?.setForegroundActive(false)
            hardwareVolume.stop()
            resetVolumeSyncState()
            syncLiveActivity()
        case .background:
            didEnterBackground = true
            isAppActive = false
            remoteClient.setForegroundActive(false)
            companionClient?.setForegroundActive(false)
            hardwareVolume.stop()
            resetVolumeSyncState()
            syncLiveActivity()
        @unknown default:
            break
        }
    }

    func syncLiveActivity() {
        guard let profile = pairedProfile else {
            liveActivityCoordinator.endAll()
            clearControlCenterSnapshot()
            return
        }
        liveActivityCoordinator.sync(
            enabled: liveActivityEnabled,
            pinned: isLiveActivityPinned,
            deviceName: profile.displayName,
            nowPlaying: nowPlaying,
            artworkFileName: liveActivityArtworkFileName,
            volumeLevel: volumeLevel,
            volumeMax: volumeMax,
            isMuted: isMuted
        )
        syncControlCenterSnapshot()
    }

    private func syncControlCenterSnapshot() {
        let hasActiveMedia = nowPlaying.tier == .session || nowPlaying.tier == .audioFallback
        let playbackKey = ControlPlaybackKey(
            isPlaying: hasActiveMedia && nowPlaying.isPlaying,
            appName: hasActiveMedia ? nowPlaying.appName : nil,
            title: hasActiveMedia ? nowPlaying.title : nil
        )
        if playbackKey != lastControlPlaybackKey {
            lastControlPlaybackKey = playbackKey
            SharedControlSnapshotStore.updatePlayback(
                isPlaying: playbackKey.isPlaying,
                appName: playbackKey.appName,
                title: playbackKey.title
            )
            scheduleControlCenterReload(kinds: [ControlWidgetKinds.playPause])
        }

        let volumeKey = ControlVolumeKey(
            volume: volumeLevel,
            maxVolume: volumeMax,
            isMuted: isMuted
        )
        if volumeKey != lastControlVolumeKey {
            lastControlVolumeKey = volumeKey
            SharedControlSnapshotStore.updateVolume(
                volume: volumeKey.volume,
                maxVolume: volumeKey.maxVolume,
                isMuted: volumeKey.isMuted
            )
            scheduleControlCenterReload(kinds: ControlWidgetKinds.volumeKinds)
        }
    }

    private func clearControlCenterSnapshot() {
        let hadSyncedState = lastControlPlaybackKey != nil || lastControlVolumeKey != nil
        lastControlPlaybackKey = nil
        lastControlVolumeKey = nil
        SharedControlSnapshotStore.clear()
        if hadSyncedState {
            scheduleControlCenterReload(kinds: ControlWidgetKinds.dynamicKinds)
        }
    }

    private func scheduleControlCenterReload(kinds: [String]) {
        pendingControlReloadKinds.formUnion(kinds)
        controlCenterReloadTask?.cancel()
        controlCenterReloadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            let toReload = Array(self.pendingControlReloadKinds)
            self.pendingControlReloadKinds.removeAll()
            self.controlCenterReloadTask = nil
            guard !toReload.isEmpty else { return }
            Task.detached(priority: .utility) {
                for kind in toReload {
                    ControlCenter.shared.reloadControls(ofKind: kind)
                }
            }
        }
    }

    private func syncHardwareVolumeState() {
        if isAppActive && hardwareVolumeEnabled {
            hardwareVolume.start()
        } else {
            hardwareVolume.stop()
        }
    }

    // MARK: - Discovery & Pairing

    func startDiscovery() {
        discovery.start()
        companionDiscovery.start()
    }

    func stopDiscovery() {
        discovery.stop()
        companionDiscovery.stop()
    }

    private func ensureIdentityAsync() async throws -> ClientIdentity {
        if let clientIdentity { return clientIdentity }
        let loaded = try await Task.detached(priority: .userInitiated) {
            try ClientIdentity.loadOrCreate()
        }.value
        self.clientIdentity = loaded
        return loaded
    }

    func beginRemotePairing(host: String, name: String) async {
        pairingErrorMessage = nil
        pairingTargetHost = host
        pairingTargetName = name
        do {
            let identity = try await ensureIdentityAsync()
            let session = ATVPairingSession(identity: identity)
            self.pairingSession = session
            pairingState = .connecting
            let serverName = try await session.start(host: host, port: 6467)
            pairingTargetName = serverName.isEmpty ? name : serverName
            pairingState = session.state
            HapticsEngine.shared.navigationTick()
        } catch {
            pairingState = .failed(error.localizedDescription)
            pairingErrorMessage = error.localizedDescription
            HapticsEngine.shared.error()
        }
    }

    func submitRemotePairingPin(_ pin: String) async -> Bool {
        guard let session = pairingSession, let host = pairingTargetHost else { return false }
        pairingErrorMessage = nil
        do {
            try await session.submitPin(pin)
            pairingState = session.state
            HapticsEngine.shared.success()

            let existing = pairedProfile
            let profile = PairedTVProfile(
                host: host,
                displayName: pairingTargetName ?? "TX5",
                remotePort: 6466,
                pairingPort: 6467,
                companionPort: existing?.companionPort ?? 8766,
                companionToken: existing?.host == host ? existing?.companionToken : nil,
                isRemotePaired: true
            )
            saveAndConnect(profile)
            return true
        } catch {
            pairingErrorMessage = error.localizedDescription
            HapticsEngine.shared.error()
            return false
        }
    }

    func startCompanionPairing(host: String, port: UInt16 = 8766) async {
        pairingErrorMessage = nil
        let client = ensureCompanionClient(host: host, port: port, token: pairedProfile?.companionToken)
        do {
            let resp = try await client.startPairing(clientName: UIDevice.current.name)
            companionChallengeId = resp.challengeId
            HapticsEngine.shared.navigationTick()
        } catch {
            pairingErrorMessage = error.localizedDescription
            HapticsEngine.shared.error()
        }
    }

    func confirmCompanionPairing(code: String) async -> Bool {
        guard let challengeId = companionChallengeId,
              var profile = pairedProfile else { return false }
        pairingErrorMessage = nil
        let client = ensureCompanionClient(host: profile.host, port: profile.companionPort, token: nil)
        do {
            let resp = try await client.confirmPairing(
                challengeId: challengeId,
                code: code,
                clientName: UIDevice.current.name
            )
            companionChallengeId = nil
            profile.companionToken = resp.token
            saveAndConnect(profile)
            HapticsEngine.shared.success()
            return true
        } catch {
            pairingErrorMessage = error.localizedDescription
            HapticsEngine.shared.error()
            return false
        }
    }

    /// Handles QR codes encoded as `orchardremote://pair?host=...&port=8766&name=TX5&challengeId=...&code=...`.
    /// Completes Tx5Companion pairing immediately, syncs real TV app icons, and starts Android TV Remote v2 pairing if needed.
    func handleScannedPairingQR(_ raw: String) async {
        pairingErrorMessage = nil
        guard let components = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let items = components.queryItems else {
            pairingErrorMessage = String(localized: "Unrecognized QR code.")
            HapticsEngine.shared.error()
            return
        }

        let params = Dictionary(uniqueKeysWithValues: items.compactMap { item -> (String, String)? in
            guard let val = item.value, !val.isEmpty else { return nil }
            return (item.name, val)
        })

        guard let host = params["host"],
              let challengeId = params["challengeId"],
              let code = params["code"] else {
            pairingErrorMessage = String(localized: "QR code is missing TV pairing parameters.")
            HapticsEngine.shared.error()
            return
        }

        let port = params["port"].flatMap { UInt16($0) } ?? 8766
        let displayName = params["name"] ?? "TX5"

        let client = ensureCompanionClient(host: host, port: port, token: nil)
        do {
            let resp = try await client.confirmPairing(
                challengeId: challengeId,
                code: code,
                clientName: UIDevice.current.name
            )
            companionChallengeId = nil

            let alreadyPairedSameHost = (pairedProfile?.host == host && pairedProfile?.isRemotePaired == true)
            let profile = PairedTVProfile(
                host: host,
                displayName: resp.deviceName.isEmpty ? displayName : resp.deviceName,
                remotePort: pairedProfile?.remotePort ?? 6466,
                pairingPort: pairedProfile?.pairingPort ?? 6467,
                companionPort: port,
                companionToken: resp.token,
                isRemotePaired: alreadyPairedSameHost
            )
            saveAndConnect(profile)
            HapticsEngine.shared.success()

            if !alreadyPairedSameHost {
                await beginRemotePairing(host: host, name: profile.displayName)
                if case .awaitingPin = pairingState {
                    // Auto-complete Google TV Remote v2 PIN via trusted Companion AccessibilityService
                    for _ in 0..<18 {
                        try? await Task.sleep(nanoseconds: 220_000_000)
                        guard case .awaitingPin = pairingState else { break }
                        if let pin = try? await client.fetchRemotePairingPin(), pin.count == 6 {
                            if await submitRemotePairingPin(pin) {
                                isDeviceSheetPresented = false
                                return
                            }
                        }
                    }
                }
            } else {
                isDeviceSheetPresented = false
            }
        } catch {
            pairingErrorMessage = error.localizedDescription
            HapticsEngine.shared.error()
        }
    }

    func forgetPairedTV() {
        remoteClient.disconnect()
        companionClient?.disconnectWebSocket()
        companionClient = nil
        pairedProfile = nil
        settings.pairedProfile = nil
        pairingState = .idle
        companionChallengeId = nil
        appIcons.removeAll()
        pendingIconPackages.removeAll()
        lastAppsRefreshAt = .distantPast
        artworkLoadTask?.cancel()
        artworkLoadTask = nil
        loadedArtworkHash = nil
        liveActivityArtworkFileName = nil
        currentArtwork = nil
        Task.detached(priority: .utility) {
            SharedLiveActivityArtworkStore.clear()
        }
        powerModeCanModify = nil
        lastSyncedPowerMode = nil
        isLiveActivityPinned = false
        pendingClipboardLink = nil
        statusToastMessage = nil
        liveActivityCoordinator.endAll()
        clearControlCenterSnapshot()
    }

    // MARK: - Connection Management

    private func saveAndConnect(_ profile: PairedTVProfile) {
        pairedProfile = profile
        settings.pairedProfile = profile
        connectUsingProfile(profile)
        refreshClipboardCastHint()
    }

    private func connectUsingProfile(_ profile: PairedTVProfile) {
        if profile.isRemotePaired {
            connectRemoteAsync(profile: profile)
        }

        let companion = ensureCompanionClient(
            host: profile.host,
            port: profile.companionPort,
            token: profile.companionToken
        )
        if profile.companionToken != nil {
            companion.connectWebSocket()
            Task { await refreshCompanionAppsAndState(force: true) }
        }
    }

    private func connectRemoteAsync(profile: PairedTVProfile) {
        if let identity = clientIdentity {
            remoteClient.connect(host: profile.host, port: profile.remotePort, identity: identity)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let identity = try? await self.ensureIdentityAsync(),
                  self.pairedProfile?.host == profile.host,
                  self.pairedProfile?.isRemotePaired == true else { return }
            self.remoteClient.connect(host: profile.host, port: profile.remotePort, identity: identity)
        }
    }

    private func ensureCompanionClient(host: String, port: UInt16, token: String?) -> CompanionClient {
        if let existing = companionClient {
            existing.updateEndpoint(host: host, port: port, token: token)
            return existing
        }
        let client = CompanionClient(host: host, port: port, token: token, timeoutInterval: 5.0)
        client.setForegroundActive(isAppActive)
        client.onVolumeUpdate = { [weak self] level, maxLevel, muted in
            self?.handleCompanionVolumeConfirmation(level: level, max: maxLevel, muted: muted)
        }
        self.companionClient = client
        return client
    }

    func reconnectAll(fromBackground: Bool = true) {
        guard let profile = pairedProfile else { return }
        if profile.isRemotePaired {
            if remoteClient.connectionState == .disconnected {
                connectRemoteAsync(profile: profile)
            } else {
                remoteClient.reconnectNow(staleThresholdSeconds: fromBackground ? 15.0 : .infinity)
            }
        }
        if let companion = companionClient, profile.companionToken != nil {
            if fromBackground || companion.connectionState != .connected {
                companion.reconnectWebSocketNow(staleThresholdSeconds: fromBackground ? 15.0 : .infinity)
                Task { await refreshCompanionAppsAndState(force: false) }
            }
        }
    }

    private func refreshCompanionAppsAndState(force: Bool = false) async {
        guard let companion = companionClient, companion.token != nil else { return }
        guard !isRefreshingCompanionState else { return }
        let now = Date()
        let appsAreFresh = !tvApps.isEmpty && now.timeIntervalSince(lastAppsRefreshAt) < 60.0
        if !force && appsAreFresh {
            if !isCompanionConnected {
                _ = try? await companion.fetchState()
            }
            return
        }

        isRefreshingCompanionState = true
        isLoadingApps = true
        defer {
            isRefreshingCompanionState = false
            isLoadingApps = false
        }
        _ = try? await companion.fetchState()
        _ = try? await companion.fetchAudioOutput()
        await syncPowerStandbyMode(force: force)
        if let fetchedApps = try? await companion.fetchApps() {
            lastAppsRefreshAt = Date()
            prefetchAppIcons(for: fetchedApps)
        }
    }

    func syncPowerStandbyMode(force: Bool = false) async {
        guard let companion = companionClient, companion.token != nil else { return }
        if !force && lastSyncedPowerMode == powerStandbyMode { return }
        let apiMode: CompanionPowerMode = (powerStandbyMode == .tvCec) ? .tvCec : .boxOnly
        if let status = try? await companion.setPowerMode(apiMode) {
            powerModeCanModify = status.canModify
            if status.canModify && status.mode == apiMode {
                lastSyncedPowerMode = powerStandbyMode
            }
        }
    }

    // MARK: - Remote Navigation & Keys

    func navigate(_ direction: RemoteNavDirection) {
        let key: RemoteKeyCode = switch direction {
        case .up: .dpadUp
        case .down: .dpadDown
        case .left: .dpadLeft
        case .right: .dpadRight
        }
        sendKey(key)
    }

    /// Driven directly by Remote v2 `RemoteImeShowWindow` (`onWindowShown` / `onWindowHidden`).
    var isTVExpectingKeyboard: Bool {
        remoteClient.imeActive
    }

    var imeFieldTraits: RemoteImeFieldTraits {
        remoteClient.imeFieldTraits
    }

    var imeCompletions: [RemoteImeCompletion] {
        remoteClient.imeCompletions
    }

    func selectTap() {
        suppressKeyboardAutoOpenUntil = .distantPast
        sendKey(.dpadCenter)
        // If user taps Select while a TV text field is active (or just focused), allow keyboard to re-open cleanly
        if !isKeyboardPresented {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 140_000_000)
                guard let self, !self.isKeyboardPresented, !self.isDeviceSheetPresented else { return }
                if self.isTVExpectingKeyboard {
                    self.dismissedKeyboardForActiveFocus = false
                    self.keyboardOpenedByTVFocus = true
                    self.applyRemoteTextToLocalField(self.currentTVInputText())
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        self.isKeyboardPresented = true
                    }
                }
            }
        }
    }

    func selectLongPressStart() {
        Task { try? await remoteClient.sendLongPressStart(.dpadCenter) }
    }

    func selectLongPressEnd() {
        Task { try? await remoteClient.sendLongPressEnd(.dpadCenter) }
    }

    func backTap() {
        if isAppPopoverPresented {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                isAppPopoverPresented = false
            }
            return
        }
        if isMediaInfoPresented {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                isMediaInfoPresented = false
            }
            return
        }
        sendKey(.back)
    }

    func homeTap() {
        sendKey(.home)
    }

    func toggleMute() {
        HapticsEngine.shared.heavyPulse()
        resetVolumeSyncState()
        sendKey(.volumeMute)
        presentVolumeHUD()
    }

    func powerToggle() {
        HapticsEngine.shared.heavyPulse()
        let isSleeping = remoteClient.isPoweredOn
        Task {
            if isSleeping {
                await syncPowerStandbyMode()
                if let companion = companionClient,
                   companion.token != nil,
                   audioOutput.autoDisconnectOnSleep,
                   audioOutput.activeRoute == .bluetooth {
                    // Release paired Bluetooth speaker while TV screen is still interactive before sleep.
                    _ = try? await companion.performAudioOutputAction(.prepareSleepDisconnect)
                }
            }
            try? await remoteClient.sendPowerToggle()
        }
    }

    func toggleCaptions() {
        sendKey(.captions)
    }

    func sendBackspace() {
        sendKey(.del)
    }

    // Live bidirectional text sync state (Remote v2 IME single source of truth)
    private var liveTextSyncTask: Task<Void, Never>?
    private var lastSyncedTVText: String = ""
    private var lastLocalEditAt: Date = .distantPast
    private var isApplyingRemoteTextSync: Bool = false
    private var isKeyboardComposing: Bool = false

    private func currentTVInputText() -> String {
        remoteClient.imeText
    }

    private func applyRemoteTextToLocalField(_ text: String) {
        isApplyingRemoteTextSync = true
        keyboardText = text
        lastSyncedTVText = text
        isApplyingRemoteTextSync = false
    }

    func handleLocalKeyboardComposingChanged(_ composing: Bool) {
        isKeyboardComposing = composing
        if composing {
            lastLocalEditAt = Date()
        }
    }

    func handleLocalKeyboardEdit(_ newValue: String, immediate: Bool) {
        guard !isApplyingRemoteTextSync else { return }
        guard newValue != lastSyncedTVText else { return }

        lastLocalEditAt = Date()
        liveTextSyncTask?.cancel()
        liveTextSyncTask = Task { @MainActor [weak self] in
            if !immediate {
                try? await Task.sleep(nanoseconds: 140_000_000)
            }
            guard !Task.isCancelled, let self else { return }
            self.lastSyncedTVText = newValue
            try? await self.remoteClient.replaceText(newValue)
        }
    }

    func sendTextToTV(_ text: String) {
        isKeyboardComposing = false
        liveTextSyncTask?.cancel()
        liveTextSyncTask = nil
        lastLocalEditAt = Date()
        lastSyncedTVText = text
        Task {
            try? await remoteClient.submitText(text)
        }
    }

    func selectImeCompletion(_ completion: RemoteImeCompletion) {
        let committed = completion.commitText
        guard !committed.isEmpty else { return }
        applyRemoteTextToLocalField(committed)
        sendTextToTV(committed)
        dismissKeyboard(closeTVInput: false)
    }

    // MARK: - AppLink Casting (Remote v2 Field 90) & Incoming URLs

    /// Checks whether the clipboard contains a recognized TV media link (YouTube / BV / PureLive / Plezy).
    /// Pre-filters with `detectedPatterns` and reads `UIPasteboard.general.string` off the main thread
    /// so pasteboard XPC never stalls 120Hz touchpad input or sheet transitions.
    func refreshClipboardCastHint(delayNanoseconds: UInt64 = 0) {
        guard clipboardCastMode != .off,
              pairedProfile?.isRemotePaired == true,
              !isKeyboardPresented,
              !isDeviceSheetPresented else {
            if pendingClipboardLink != nil { pendingClipboardLink = nil }
            return
        }
        let changeCount = UIPasteboard.general.changeCount
        if changeCount == consumedClipboardChangeCount {
            if pendingClipboardLink != nil { pendingClipboardLink = nil }
            return
        }
        clipboardCheckTask?.cancel()
        clipboardCheckTask = Task { @MainActor [weak self] in
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
                guard !Task.isCancelled else { return }
            }
            let patterns = try? await UIPasteboard.general.detectedPatterns(for: [\.probableWebURL, \.links])
            let hasLink = patterns?.isEmpty == false
            guard !Task.isCancelled, let self else { return }
            guard UIPasteboard.general.changeCount == changeCount,
                  changeCount != self.consumedClipboardChangeCount,
                  self.clipboardCastMode != .off,
                  !self.isKeyboardPresented,
                  !self.isDeviceSheetPresented else { return }

            guard hasLink else {
                if self.pendingClipboardLink != nil {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                        self.pendingClipboardLink = nil
                    }
                }
                return
            }

            let extracted: ExtractedTVAppLink? = await Task.detached(priority: .utility) {
                guard let raw = UIPasteboard.general.string else { return nil }
                return TVAppLinkExtractor.extract(from: raw)
            }.value

            guard !Task.isCancelled else { return }
            guard UIPasteboard.general.changeCount == changeCount,
                  changeCount != self.consumedClipboardChangeCount,
                  self.clipboardCastMode != .off,
                  !self.isKeyboardPresented,
                  !self.isDeviceSheetPresented else { return }

            guard let extracted, extracted.isRecognizedTVMediaLink else {
                // Non-media URL (or user declined Paste): ignore for this clipboard changeCount.
                self.consumedClipboardChangeCount = changeCount
                if self.pendingClipboardLink != nil {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                        self.pendingClipboardLink = nil
                    }
                }
                return
            }

            // Persist deduplication by normalized URL so the same link never re-triggers after relaunch.
            if extracted.urlString == self.settings.lastAutoCastLink {
                self.consumedClipboardChangeCount = changeCount
                if self.pendingClipboardLink != nil {
                    self.pendingClipboardLink = nil
                }
                return
            }

            switch self.clipboardCastMode {
            case .autoCast:
                self.consumedClipboardChangeCount = changeCount
                self.settings.lastAutoCastLink = extracted.urlString
                self.pendingClipboardLink = nil
                self.castAppLink(extracted, isAutoCast: true)
            case .smartBanner:
                if self.pendingClipboardLink != extracted {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        self.pendingClipboardLink = extracted
                    }
                }
            case .off:
                break
            }
        }
    }

    func dismissClipboardCastHint() {
        consumedClipboardChangeCount = UIPasteboard.general.changeCount
        if let pending = pendingClipboardLink {
            settings.lastAutoCastLink = pending.urlString
        }
        withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
            pendingClipboardLink = nil
        }
    }

    func castPendingClipboardLink() {
        guard let link = pendingClipboardLink else {
            castClipboardLink()
            return
        }
        consumedClipboardChangeCount = UIPasteboard.general.changeCount
        settings.lastAutoCastLink = link.urlString
        withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
            pendingClipboardLink = nil
        }
        castAppLink(link)
    }

    func castClipboardLink() {
        consumedClipboardChangeCount = UIPasteboard.general.changeCount
        if pendingClipboardLink != nil {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                pendingClipboardLink = nil
            }
        }
        guard let raw = UIPasteboard.general.string,
              let extracted = TVAppLinkExtractor.extract(from: raw) else {
            HapticsEngine.shared.error()
            showStatusToast(String(localized: "No link found in clipboard"))
            return
        }
        settings.lastAutoCastLink = extracted.urlString
        castAppLink(extracted)
    }

    func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    func clipboardBannerTitle(for link: ExtractedTVAppLink) -> String {
        switch link.targetApp {
        case .youtube: String(localized: "Cast to YouTube")
        case .bv: String(localized: "Cast to BV")
        case .pureLive: String(localized: "Cast to PureLive")
        case .plezy: String(localized: "Cast to Plezy")
        case .generic: String(localized: "Cast Link")
        }
    }

    func clipboardBannerIcon(for link: ExtractedTVAppLink) -> String {
        switch link.targetApp {
        case .youtube: "play.rectangle.fill"
        case .bv: "tv.fill"
        case .pureLive: "dot.radiowaves.left.and.right"
        case .plezy: "film.fill"
        case .generic: "airplayvideo"
        }
    }

    func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == "orchardremote" else { return }
        let host = url.host?.lowercased() ?? ""
        if host == "pair" {
            Task { await handleScannedPairingQR(url.absoluteString) }
            return
        }
        if host == "cast" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let raw = items.first(where: { $0.name == "url" })?.value
                ?? items.first(where: { $0.name == "text" })?.value
                ?? ""
            guard let extracted = TVAppLinkExtractor.extract(from: raw) else {
                HapticsEngine.shared.error()
                showStatusToast(String(localized: "Invalid TV link"))
                return
            }
            castAppLink(extracted)
        }
    }

    func castAppLink(_ link: ExtractedTVAppLink, isAutoCast: Bool = false) {
        guard let profile = pairedProfile, profile.isRemotePaired else {
            HapticsEngine.shared.error()
            showStatusToast(String(localized: "Pair TV Remote first"))
            isDeviceSheetPresented = true
            return
        }
        if isAppPopoverPresented {
            withAnimation(.spring(response: 0.2, dampingFraction: 0.86)) {
                isAppPopoverPresented = false
            }
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.remoteClient.connectionState == .disconnected {
                if let identity = try? await self.ensureIdentityAsync() {
                    self.remoteClient.connect(host: profile.host, port: profile.remotePort, identity: identity)
                }
            }
            if !self.remoteClient.isPoweredOn && self.isRemoteConnected {
                try? await self.remoteClient.sendWake()
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            do {
                try await self.remoteClient.sendAppLink(link.urlString)
                HapticsEngine.shared.success()
                self.showStatusToast(self.castSuccessLabel(for: link, isAutoCast: isAutoCast))
            } catch {
                HapticsEngine.shared.error()
                self.showStatusToast(String(localized: "Failed to send link to TV"))
            }
        }
    }

    private func castSuccessLabel(for link: ExtractedTVAppLink, isAutoCast: Bool) -> String {
        let target: String = switch link.targetApp {
        case .youtube: "YouTube"
        case .bv: "BV"
        case .pureLive: String(localized: "PureLive")
        case .plezy: "Plezy"
        case .generic: link.displayHost.isEmpty ? String(localized: "Link") : link.displayHost
        }
        if isAutoCast {
            return String(localized: "Auto-cast to \(target)")
        }
        return String(localized: "Sent to \(target)")
    }

    private func showStatusToast(_ message: String, icon: String = "airplayvideo") {
        statusToastTask?.cancel()
        statusToastIcon = icon
        withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
            statusToastMessage = message
        }
        statusToastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                self.statusToastMessage = nil
            }
        }
    }

    // MARK: - Bluetooth Audio Output Control

    func refreshAudioOutput() {
        guard let companion = companionClient, companion.token != nil else { return }
        Task { _ = try? await companion.fetchAudioOutput() }
    }

    func openTVAudioOutputDialog() {
        runAudioOutputAction(.openOutputDialog)
    }

    func openTVBluetoothPairing() {
        runAudioOutputAction(.openPairing)
    }

    func openTVBluetoothSettings() {
        runAudioOutputAction(.openSettings)
    }

    func switchAudioOutputToTV() {
        runAudioOutputAction(.switchHdmi)
    }

    func connectBluetoothDevice(_ device: BluetoothAudioDevice) {
        runAudioOutputAction(.connect, address: device.address, deviceName: device.name)
    }

    func disconnectBluetoothDevice(_ device: BluetoothAudioDevice) {
        runAudioOutputAction(.disconnect, address: device.address, deviceName: device.name)
    }

    func setMuteOnBluetoothDisconnect(_ enabled: Bool) {
        guard let companion = companionClient, companion.token != nil else { return }
        Task {
            _ = try? await companion.performAudioOutputAction(.setNightGuard, muteOnDisconnect: enabled)
        }
    }

    func setPreferredBluetoothDevice(_ device: BluetoothAudioDevice?) {
        guard let companion = companionClient, companion.token != nil else { return }
        HapticsEngine.shared.navigationTick(intensity: 0.45)
        Task {
            _ = try? await companion.performAudioOutputAction(
                .setPreferred,
                address: device?.address ?? "",
                deviceName: device?.name ?? ""
            )
        }
    }

    func setBluetoothAutoReconnect(_ enabled: Bool) {
        guard let companion = companionClient, companion.token != nil else { return }
        Task {
            _ = try? await companion.performAudioOutputAction(.setAutoPolicy, autoReconnectEnabled: enabled)
        }
    }

    func setBluetoothAutoDisconnectOnSleep(_ enabled: Bool) {
        guard let companion = companionClient, companion.token != nil else { return }
        Task {
            _ = try? await companion.performAudioOutputAction(.setAutoPolicy, autoDisconnectOnSleep: enabled)
        }
    }

    private func runAudioOutputAction(
        _ action: CompanionAudioOutputAction,
        address: String? = nil,
        deviceName: String? = nil
    ) {
        guard let companion = companionClient, companion.token != nil else { return }
        guard !isAudioOutputActionInFlight else { return }
        isAudioOutputActionInFlight = true
        HapticsEngine.shared.buttonClick()
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isAudioOutputActionInFlight = false }
            do {
                let resp = try await companion.performAudioOutputAction(
                    action,
                    address: address,
                    deviceName: deviceName
                )
                if resp.handled {
                    HapticsEngine.shared.success()
                } else {
                    HapticsEngine.shared.navigationTick()
                }
            } catch {
                HapticsEngine.shared.error()
                self.showStatusToast(String(localized: "Failed to control TV audio output"), icon: "headphones")
            }
        }
    }

    private func sendKey(_ key: RemoteKeyCode) {
        Task { try? await remoteClient.sendKey(key, direction: .short) }
    }

    // MARK: - Hardware Volume Interception & Interactive HUD Sync

    private var knownVolumeMax: Int {
        max(remoteClient.volumeMax, companionVolumeMax)
    }

    private var canUseDirectCompanionVolume: Bool {
        isCompanionConnected && companionClient?.token != nil && knownVolumeMax > 0
    }

    private func handleHardwareVolumeStep(_ direction: HardwareVolumeController.Direction) {
        let now = Date().timeIntervalSinceReferenceDate
        let isRapidHoldRepeat = (lastHardwareVolumeDirection == direction) && (now - lastHardwareVolumeStepAt < 0.15)
        lastHardwareVolumeStepAt = now
        lastHardwareVolumeDirection = direction

        if canUseDirectCompanionVolume {
            let maxVol = knownVolumeMax
            let base = directVolumeTarget ?? hudVolumeLevel
            let next = min(maxVol, max(0, base + (direction == .up ? 1 : -1)))
            let hitBoundary = (next == 0 || next == maxVol) && next != base
            if !isRapidHoldRepeat || hitBoundary {
                HapticsEngine.shared.navigationTick(intensity: hitBoundary ? 0.58 : 0.40)
            }
            directVolumeTarget = next
            if hudVolumeLevel != next { hudVolumeLevel = next }
            if next > 0 && hudIsMuted { hudIsMuted = false }
            presentVolumeHUD(fromConsecutiveStep: showVolumeHUD)
            enqueueDirectCompanionVolume(next)
            return
        }

        if !isRapidHoldRepeat {
            HapticsEngine.shared.navigationTick(intensity: 0.40)
        }
        ensureVolumeSyncBaseline()
        let syncDir: VolumeStepDirection = (direction == .up) ? .up : .down
        let keyToDispatch = volumeSync.applyHardwareStep(syncDir)
        syncDisplayedVolumeFromStateMachine()
        presentVolumeHUD(fromConsecutiveStep: showVolumeHUD)
        if let keyToDispatch {
            dispatchSingleFlightVolumeKey(keyToDispatch)
        }
    }

    func handleVolumeHUDDragChanged(level: Int) {
        if canUseDirectCompanionVolume {
            let maxVol = knownVolumeMax
            let clamped = min(maxVol, max(0, level))
            let previousDisplayed = hudVolumeLevel
            volumeSync.isDragging = true
            directVolumeTarget = clamped
            if hudVolumeLevel != clamped { hudVolumeLevel = clamped }
            if clamped > 0 && hudIsMuted { hudIsMuted = false }
            if clamped != previousDisplayed {
                HapticsEngine.shared.navigationTick(intensity: 0.38)
            }
            volumeHUDTask?.cancel()
            volumeHUDTask = nil
            if volumeHUDStage != .expanded {
                volumeHUDStage = .expanded
            }
            if !showVolumeHUD {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                    showVolumeHUD = true
                }
            }
            enqueueDirectCompanionVolume(clamped)
            return
        }

        ensureVolumeSyncBaseline()
        let previousDisplayed = volumeSync.displayedLevel
        let keyToDispatch = volumeSync.applyAbsoluteTarget(level, isDragging: true)
        syncDisplayedVolumeFromStateMachine()
        if volumeSync.displayedLevel != previousDisplayed {
            HapticsEngine.shared.navigationTick(intensity: 0.38)
        }
        volumeHUDTask?.cancel()
        volumeHUDTask = nil
        if volumeHUDStage != .expanded {
            volumeHUDStage = .expanded
        }
        if !showVolumeHUD {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                showVolumeHUD = true
            }
        }
        if let keyToDispatch {
            dispatchSingleFlightVolumeKey(keyToDispatch)
        }
    }

    func handleVolumeHUDDragEnded() {
        let keyToDispatch = volumeSync.endDragging()
        if canUseDirectCompanionVolume {
            if !directVolumeInFlight && pendingDirectVolumeTarget == nil {
                directVolumeTarget = nil
            }
        } else {
            syncDisplayedVolumeFromStateMachine()
            if let keyToDispatch {
                dispatchSingleFlightVolumeKey(keyToDispatch)
            }
        }
        if volumeHUDStage == .expanded {
            volumeHUDStage = .slim
        }
        scheduleVolumeHUDHide()
    }

    func handleVolumeHUDBoundaryHit() {
        HapticsEngine.shared.navigationTick(intensity: 0.62)
    }

    private func enqueueDirectCompanionVolume(_ target: Int) {
        pendingDirectVolumeTarget = target
        directVolumeGuardUntil = Date().addingTimeInterval(0.35)
        guard !directVolumeInFlight, let companion = companionClient else { return }

        directVolumeInFlight = true
        directVolumeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.directVolumeInFlight = false
                self.directVolumeTask = nil
                if self.pendingDirectVolumeTarget == nil && !self.volumeSync.isDragging {
                    self.directVolumeTarget = nil
                }
            }
            while let nextTarget = self.pendingDirectVolumeTarget, !Task.isCancelled {
                self.pendingDirectVolumeTarget = nil
                self.directVolumeGuardUntil = Date().addingTimeInterval(0.35)
                do {
                    try await companion.fastSetVolume(nextTarget, showUi: true)
                } catch {
                    self.pendingDirectVolumeTarget = nil
                    self.directVolumeTarget = nil
                    break
                }
            }
        }
    }

    private func handleCompanionVolumeConfirmation(level: Int, max: Int, muted: Bool) {
        if max > 0 {
            companionVolumeMax = max
        }
        volumeSync.syncBaseline(level: level, max: max, muted: muted)
        if liveActivityCoordinator.isActive {
            syncLiveActivity()
        }
        if directVolumeInFlight || pendingDirectVolumeTarget != nil || volumeSync.isDragging || Date() < directVolumeGuardUntil {
            return
        }
        if hudVolumeLevel != level { hudVolumeLevel = level }
        if hudIsMuted != muted { hudIsMuted = muted }
    }

    private func handleTVVolumeConfirmation(level: Int, max: Int, muted: Bool) {
        volumeInFlightTimeoutTask?.cancel()
        volumeInFlightTimeoutTask = nil
        if liveActivityCoordinator.isActive {
            syncLiveActivity()
        }
        if directVolumeInFlight || pendingDirectVolumeTarget != nil || Date() < directVolumeGuardUntil {
            // While direct Companion set_volume is driving the TV, keep baseline updated without
            // letting delayed Remote v2 notifications snap the 120Hz HUD backward.
            volumeSync.syncBaseline(level: level, max: max, muted: muted)
            return
        }
        let nextKey = volumeSync.receiveConfirmation(level: level, max: max, muted: muted)
        syncDisplayedVolumeFromStateMachine()
        if let nextKey {
            dispatchSingleFlightVolumeKey(nextKey)
        }
    }

    private func dispatchSingleFlightVolumeKey(_ key: RemoteKeyCode) {
        volumeInFlightTimeoutTask?.cancel()
        volumeInFlightTimeoutTask = Task { @MainActor [weak self] in
            // Allow 380ms for TVs whose InputDispatcher stalls 100-270ms per virtual-remote key.
            try? await Task.sleep(nanoseconds: 380_000_000)
            guard !Task.isCancelled, let self else { return }
            self.volumeInFlightTimeoutTask = nil
            let nextKey = self.volumeSync.handleInFlightTimeout()
            self.syncDisplayedVolumeFromStateMachine()
            if let nextKey {
                self.dispatchSingleFlightVolumeKey(nextKey)
            }
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.remoteClient.sendKey(key, direction: .short)
            } catch {
                self.resetVolumeSyncState()
            }
        }
    }

    private func ensureVolumeSyncBaseline() {
        if volumeSync.maxLevel == 0 && knownVolumeMax > 0 {
            volumeSync.syncBaseline(
                level: remoteClient.volumeLevel,
                max: knownVolumeMax,
                muted: remoteClient.isMuted
            )
        }
    }

    private func syncDisplayedVolumeFromStateMachine() {
        let nextLevel = volumeSync.displayedLevel
        let nextMuted = volumeSync.displayedMuted
        if hudVolumeLevel != nextLevel {
            hudVolumeLevel = nextLevel
        }
        if hudIsMuted != nextMuted {
            hudIsMuted = nextMuted
        }
    }

    private func resetVolumeSyncState() {
        volumeInFlightTimeoutTask?.cancel()
        volumeInFlightTimeoutTask = nil
        directVolumeTask?.cancel()
        directVolumeTask = nil
        directVolumeInFlight = false
        pendingDirectVolumeTarget = nil
        directVolumeTarget = nil
        directVolumeGuardUntil = .distantPast
        volumeSync.reset()
        volumeSync.syncBaseline(
            level: remoteClient.volumeLevel,
            max: knownVolumeMax,
            muted: remoteClient.isMuted
        )
        syncDisplayedVolumeFromStateMachine()
    }

    private func presentVolumeHUD(fromConsecutiveStep: Bool = false) {
        if !showVolumeHUD {
            volumeHUDStage = .initial
            withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                showVolumeHUD = true
            }
        } else if fromConsecutiveStep && !volumeSync.isDragging && volumeHUDStage != .slim {
            // Matching iOS SBVolumeHUDView: first tap shows medium capsule, consecutive presses slim down.
            volumeHUDStage = .slim
        }
        if !volumeSync.isDragging {
            scheduleVolumeHUDHide()
        }
    }

    private func scheduleVolumeHUDHide() {
        volumeHUDTask?.cancel()
        volumeHUDTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self, !self.volumeSync.isDragging else { return }
            withAnimation(.easeIn(duration: 0.22)) {
                self.showVolumeHUD = false
            }
        }
    }

    // MARK: - Adaptive Media Controls

    func togglePlayPause() {
        HapticsEngine.shared.buttonClick()
        if let companion = companionClient,
           companion.token != nil,
           nowPlaying.tier == .session,
           nowPlaying.canPause {
            Task { try? await companion.fastMediaAction(.toggle) }
        } else {
            sendKey(.mediaPlayPause)
        }
    }

    func seekTo(positionMs: Int64) {
        guard let companion = companionClient, companion.token != nil else { return }
        Task { try? await companion.fastSeek(positionMs: positionMs) }
    }

    func skipRelative(seconds: Int) {
        let deltaMs = Int64(seconds) * 1000
        if let companion = companionClient,
           companion.token != nil,
           nowPlaying.tier == .session,
           nowPlaying.canSeek {
            Task {
                let resp = try? await companion.fastSeekRelative(deltaMs: deltaMs)
                let handled = resp.map { $0.handled ?? $0.ok } ?? false
                if !handled {
                    self.fallbackStepSeek(forward: seconds > 0)
                }
            }
        } else {
            fallbackStepSeek(forward: seconds > 0)
        }
    }

    func blindScrubStep(_ deltaSteps: Int) {
        guard deltaSteps != 0 else { return }
        let forward = deltaSteps > 0
        let count = min(5, abs(deltaSteps))
        Task {
            for _ in 0..<count {
                fallbackStepSeek(forward: forward)
                try? await Task.sleep(nanoseconds: 45_000_000)
            }
        }
    }

    private func fallbackStepSeek(forward: Bool) {
        // For players without MediaSession (e.g. BV), DPAD right/left performs native 10s jump.
        sendKey(forward ? .dpadRight : .dpadLeft)
    }

    func skipPrevious() {
        if let companion = companionClient, companion.token != nil, nowPlaying.canSkipPrevious {
            Task { try? await companion.fastMediaAction(.previous) }
        } else {
            sendKey(.mediaPrevious)
        }
    }

    func skipNext() {
        if let companion = companionClient, companion.token != nil, nowPlaying.canSkipNext {
            Task { try? await companion.fastMediaAction(.next) }
        } else {
            sendKey(.mediaNext)
        }
    }

    func setPlaybackSpeed(_ speed: Double) {
        guard let companion = companionClient, companion.token != nil else { return }
        Task { _ = try? await companion.fastSetPlaybackSpeed(speed) }
    }

    func skipToQueueItem(_ queueId: Int64) {
        guard let companion = companionClient, companion.token != nil else { return }
        Task { _ = try? await companion.fastSkipToQueueItem(queueId) }
    }

    func sendMediaCustomAction(_ action: String) {
        guard let companion = companionClient, companion.token != nil else { return }
        Task { _ = try? await companion.fastSendCustomAction(action) }
    }

    // MARK: - App Launcher Popover (Design 2)

    func toggleAppPopover() {
        HapticsEngine.shared.heavyPulse()
        withAnimation(.spring(response: 0.26, dampingFraction: 0.78)) {
            isAppPopoverPresented.toggle()
        }
        if isAppPopoverPresented {
            // Delay background refresh slightly until the 120Hz spring animation finishes so zero frames drop
            Task {
                if !tvApps.isEmpty {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
                await refreshCompanionAppsAndState(force: false)
            }
        }
    }

    func launchApp(_ app: TVAppItem) {
        withAnimation(.spring(response: 0.2, dampingFraction: 0.86)) {
            isAppPopoverPresented = false
        }
        Task {
            if !remoteClient.isPoweredOn && isRemoteConnected {
                try? await remoteClient.sendWake()
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            if let companion = companionClient, companion.token != nil {
                try? await companion.fastLaunchApp(packageName: app.packageName)
            }
        }
    }

    func icon(for app: TVAppItem) -> UIImage? {
        appIcons[app.packageName]
    }

    private static let iconCacheDirectory: URL? = {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        // Clean up legacy larger icon cache directory if present
        let legacyDir = caches.appendingPathComponent("tv_app_icons_v2", isDirectory: true)
        try? FileManager.default.removeItem(at: legacyDir)

        let dir = caches.appendingPathComponent("tv_app_icons_v3", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private func prefetchAppIcons(for apps: [TVAppItem]) {
        guard let companion = companionClient, let token = companion.token else { return }
        let cacheDir = Self.iconCacheDirectory

        // Only fetch icons not already resident in memory and not currently in-flight.
        var toLoad: [(pkg: String, url: URL)] = []
        for app in apps {
            let pkg = app.packageName
            guard appIcons[pkg] == nil, !pendingIconPackages.contains(pkg) else { continue }
            guard let url = companion.appIconURL(packageName: pkg) else { continue }
            pendingIconPackages.insert(pkg)
            toLoad.append((pkg, url))
        }
        guard !toLoad.isEmpty else { return }

        let itemsToLoad = toLoad
        Task { [weak self] in
            guard let self else { return }
            defer {
                for item in itemsToLoad {
                    self.pendingIconPackages.remove(item.pkg)
                }
            }

            // Cap concurrent disk/network icon fetches to 4 so TX5's HTTP server and iPhone memory stay smooth,
            // and batch-commit decoded images to avoid N consecutive SwiftUI Observable invalidations.
            let loaded: [(String, UIImage)] = await Task.detached(priority: .utility) {
                var results: [(String, UIImage)] = []
                results.reserveCapacity(itemsToLoad.count)

                await withTaskGroup(of: (String, UIImage)?.self) { group in
                    var nextIdx = 0
                    let maxConcurrency = 4

                    func enqueueNext() {
                        guard nextIdx < itemsToLoad.count else { return }
                        let item = itemsToLoad[nextIdx]
                        nextIdx += 1
                        group.addTask {
                            let fileURL = cacheDir?.appendingPathComponent("\(item.pkg).png")
                            if let fileURL,
                               let diskData = try? Data(contentsOf: fileURL),
                               let raw = UIImage(data: diskData) {
                                return (item.pkg, raw.preparingForDisplay() ?? raw)
                            }

                            var req = URLRequest(url: item.url)
                            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                            guard let (data, resp) = try? await Self.mediaImageSession.data(for: req),
                                  let http = resp as? HTTPURLResponse,
                                  http.statusCode == 200,
                                  let raw = UIImage(data: data) else {
                                return nil
                            }
                            if let fileURL {
                                try? data.write(to: fileURL, options: .atomic)
                            }
                            return (item.pkg, raw.preparingForDisplay() ?? raw)
                        }
                    }

                    for _ in 0..<min(maxConcurrency, itemsToLoad.count) {
                        enqueueNext()
                    }
                    while let pair = await group.next() {
                        if let pair {
                            results.append(pair)
                        }
                        enqueueNext()
                    }
                }
                return results
            }.value

            guard !loaded.isEmpty else { return }
            var merged = self.appIcons
            for (pkg, image) in loaded {
                merged[pkg] = image
            }
            self.appIcons = merged
        }
    }

    // MARK: - Keyboard State & Artwork Sync

    func requestOpenKeyboardAfterSheetDismiss() {
        pendingKeyboardAfterSheetDismiss = true
    }

    func consumePendingKeyboardOpenIfNeeded() {
        guard pendingKeyboardAfterSheetDismiss else { return }
        pendingKeyboardAfterSheetDismiss = false
        openKeyboardManually()
    }

    func openKeyboardManually() {
        dismissedKeyboardForActiveFocus = false
        keyboardOpenedByTVFocus = false
        applyRemoteTextToLocalField(currentTVInputText())
        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
            isKeyboardPresented = true
        }
    }

    func dismissKeyboard(closeTVInput: Bool = false) {
        let shouldCloseTV = closeTVInput && isTVExpectingKeyboard
        dismissedKeyboardForActiveFocus = true
        keyboardOpenedByTVFocus = false
        isKeyboardComposing = false
        suppressKeyboardAutoOpenUntil = Date().addingTimeInterval(1.2)
        scheduleCooldownExpiryCheck()
        liveTextSyncTask?.cancel()
        liveTextSyncTask = nil
        withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
            isKeyboardPresented = false
        }
        if closeTVInput {
            remoteClient.clearLocalImeState()
        }
        if shouldCloseTV {
            sendKey(.back)
        }
    }

    /// Event-driven reactive observer using Swift Observation (`withObservationTracking`),
    /// eliminating the 250ms polling timer while reacting instantaneously to TV IME, volume, and media changes.
    private func startStateObservation() {
        observationGeneration &+= 1
        let activeGen = observationGeneration
        registerObservationTracking(generation: activeGen)
    }

    private func registerObservationTracking(generation activeGen: UInt64) {
        guard activeGen == observationGeneration else { return }
        withObservationTracking {
            reconcileObservedState()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleObservationReconcile(generation: activeGen)
            }
        }
    }

    private func scheduleObservationReconcile(generation activeGen: UInt64) {
        guard activeGen == observationGeneration, !observationScheduled else { return }
        observationScheduled = true
        Task { @MainActor [weak self] in
            guard let self, activeGen == self.observationGeneration else { return }
            self.observationScheduled = false
            self.registerObservationTracking(generation: activeGen)
        }
    }

    private func scheduleCooldownExpiryCheck() {
        cooldownResetTask?.cancel()
        let remaining = suppressKeyboardAutoOpenUntil.timeIntervalSinceNow
        guard remaining > 0 else { return }
        let sleepNs = UInt64((remaining + 0.05) * 1_000_000_000)
        cooldownResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: sleepNs)
            guard !Task.isCancelled, let self else { return }
            self.cooldownResetTask = nil
            self.reconcileObservedState()
        }
    }

    private func reconcileObservedState() {
        // Touch non-volume reactive dependencies up front so `withObservationTracking` registers them.
        // Volume updates are handled directly in `handleTVVolumeConfirmation` / `handleCompanionVolumeConfirmation`
        // so high-frequency volume holds never re-run IME/artwork/state reconciliation on the main thread.
        _ = pairedProfile
        _ = companionClient?.connectionState
        let np = nowPlaying
        updatePlaybackSurfaceFlags(from: np)
        let audio = audioOutput
        _ = remoteClient.imeActive
        let currentImeGen = remoteClient.imeShowGeneration
        _ = remoteClient.imeText

        if audio.lastDisconnectTimestampMs > 0 {
            if lastObservedAudioDisconnectMs == 0 {
                // Establish baseline on initial connect so historical disconnects don't toast.
                lastObservedAudioDisconnectMs = audio.lastDisconnectTimestampMs
            } else if audio.lastDisconnectTimestampMs != lastObservedAudioDisconnectMs {
                lastObservedAudioDisconnectMs = audio.lastDisconnectTimestampMs
                let ageMs = Int64(Date().timeIntervalSince1970 * 1000) - audio.lastDisconnectTimestampMs
                if isAppActive && ageMs >= -5_000 && ageMs < 15_000 {
                    let deviceName = audio.lastDisconnectDeviceName ?? String(localized: "Bluetooth Audio")
                    if audio.lastDisconnectAutoMuted {
                        showStatusToast(
                            String(localized: "\(deviceName) disconnected · TV muted"),
                            icon: "speaker.slash.fill"
                        )
                    } else {
                        showStatusToast(
                            String(localized: "\(deviceName) disconnected · TV audio"),
                            icon: "tv"
                        )
                    }
                }
            }
        }

        if isAppActive {
            let now = Date()
            let inCooldown = now < suppressKeyboardAutoOpenUntil
            if inCooldown && cooldownResetTask == nil {
                scheduleCooldownExpiryCheck()
            }

            let tvWantsKeyboard = isTVExpectingKeyboard
            if currentImeGen != lastObservedImeShowGeneration {
                lastObservedImeShowGeneration = currentImeGen
                if !inCooldown {
                    dismissedKeyboardForActiveFocus = false
                }
            }

            if tvWantsKeyboard {
                let remoteText = currentTVInputText()
                if !inCooldown && !isKeyboardPresented && !dismissedKeyboardForActiveFocus && !isDeviceSheetPresented {
                    keyboardOpenedByTVFocus = true
                    applyRemoteTextToLocalField(remoteText)
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        isKeyboardPresented = true
                    }
                } else if isKeyboardPresented,
                          !isKeyboardComposing,
                          now.timeIntervalSince(lastLocalEditAt) > 0.75,
                          remoteText != lastSyncedTVText {
                    // Mirror external TV-side edits (e.g. voice or remote delete) without fighting active typing
                    applyRemoteTextToLocalField(remoteText)
                }
            } else {
                if !inCooldown {
                    dismissedKeyboardForActiveFocus = false
                }
                if keyboardOpenedByTVFocus && isKeyboardPresented {
                    keyboardOpenedByTVFocus = false
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                        isKeyboardPresented = false
                    }
                }
            }
        }

        // Sync media artwork off-main-thread when hash changes
        let newHash = np.artworkHash
        if newHash != loadedArtworkHash {
            loadedArtworkHash = newHash
            if let newHash, !newHash.isEmpty {
                liveActivityArtworkFileName = SharedLiveActivityArtworkStore.existingFileName(for: newHash)
            } else {
                liveActivityArtworkFileName = nil
            }
            artworkLoadTask?.cancel()
            artworkLoadTask = Task { @MainActor [weak self] in
                await self?.loadArtwork(hash: newHash)
            }
        }

        syncLiveActivity()
    }

    private func loadArtwork(hash: String?) async {
        guard let hash, !hash.isEmpty,
              let companion = companionClient,
              let token = companion.token,
              let url = companion.artworkURL(hash: hash) else {
            currentArtwork = nil
            let hadFile = liveActivityArtworkFileName != nil
            liveActivityArtworkFileName = nil
            Task.detached(priority: .utility) {
                SharedLiveActivityArtworkStore.clear()
            }
            if hadFile {
                syncLiveActivity()
            }
            return
        }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await Self.mediaImageSession.data(for: req),
              !Task.isCancelled,
              let http = resp as? HTTPURLResponse,
              http.statusCode == 200 else {
            if !Task.isCancelled {
                currentArtwork = nil
                if liveActivityArtworkFileName != nil {
                    liveActivityArtworkFileName = nil
                    syncLiveActivity()
                }
            }
            return
        }

        // Decode & pre-render JPEG off the main thread for MediaInfoSheet, and write a compact
        // 144×144 square JPEG into the App Group container for Dynamic Island & Lock Screen.
        let processed: (image: UIImage?, sharedFileName: String?) = await Task.detached(priority: .utility) {
            let sharedFileName = SharedLiveActivityArtworkStore.save(imageData: data, hash: hash)
            guard let raw = UIImage(data: data) else { return (nil, sharedFileName) }
            return (raw.preparingForDisplay() ?? raw, sharedFileName)
        }.value

        guard !Task.isCancelled, loadedArtworkHash == hash else { return }
        currentArtwork = processed.image
        if liveActivityArtworkFileName != processed.sharedFileName {
            liveActivityArtworkFileName = processed.sharedFileName
            syncLiveActivity()
        }
    }
}

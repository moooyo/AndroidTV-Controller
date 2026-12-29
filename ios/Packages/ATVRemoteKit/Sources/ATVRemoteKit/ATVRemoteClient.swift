import Foundation
import Network
import Security

public enum RemoteConnectionState: Sendable, Equatable {
    case disconnected
    case connecting
    case connected
    case reconnecting(attempt: Int)
    case needsPairing
}

public enum RemoteClientError: Error, Sendable, Equatable, LocalizedError {
    case notConnected
    case sendFailed(String)
    case needsPairing

    public var errorDescription: String? {
        switch self {
        case .notConnected:
            return String(localized: "Remote client is not connected to the TV.", bundle: .module)
        case .sendFailed(let reason):
            return String(localized: "Failed to send remote command: \(reason)", bundle: .module)
        case .needsPairing:
            return String(localized: "TV rejected client certificate; pairing is required.", bundle: .module)
        }
    }
}

/// Persistent Android TV Remote Protocol v2 control client (TCP port 6466 over TLS).
@MainActor
@Observable
public final class ATVRemoteClient {
    // MARK: - Reactive State

    public private(set) var connectionState: RemoteConnectionState = .disconnected
    public private(set) var isPoweredOn: Bool = false
    public private(set) var volumeLevel: Int = 0
    public private(set) var volumeMax: Int = 0
    public private(set) var isMuted: Bool = false
    /// Invoked on `@MainActor` for every `RemoteSetVolumeLevel` frame received from the TV,
    /// including confirmations where the numeric level is unchanged (e.g. clamped at 0 or max).
    @ObservationIgnored
    public var onVolumeConfirmation: (@MainActor (_ level: Int, _ max: Int, _ muted: Bool) -> Void)?
    public private(set) var currentAppPackage: String?
    public private(set) var currentAppLabel: String?
    public private(set) var imeCounter: Int = 0
    public private(set) var fieldCounter: Int = 0
    public private(set) var imeInputType: Int32 = 0
    public private(set) var imeOptions: Int32 = 0
    public private(set) var imeActionId: Int32 = 0
    public private(set) var imeHintText: String = ""
    public private(set) var imeCompletions: [RemoteImeCompletion] = []
    public private(set) var imeActive: Bool = false
    public private(set) var imeShowGeneration: Int = 0
    public private(set) var imeText: String = ""
    public private(set) var tvDeviceInfo: RemoteDeviceInfo?

    /// Mapped iOS input field traits derived from Android TV's `EditorInfo`.
    public var imeFieldTraits: RemoteImeFieldTraits {
        RemoteImeFieldTraits(
            inputType: imeInputType,
            imeOptions: imeOptions,
            hintText: imeHintText
        )
    }

    /// Resolves the Android `EditorInfo` action ID for `InputConnection.performEditorAction`,
    /// or `nil` when the TV field left `imeOptions` as unspecified/none (requiring a key fallback).
    public var resolvedEditorAction: Int32? {
        if imeActionId != 0 {
            return imeActionId
        }
        let masked = imeOptions & 0xFF
        if (2...6).contains(masked) {
            return masked
        }
        return nil
    }

    // MARK: - Configuration

    public let connectTimeout: TimeInterval
    public let clientDeviceInfo: RemoteDeviceInfo

    // MARK: - Connection Lifecycle

    private var targetHost: String?
    private var targetPort: UInt16 = 6466
    private var identity: ClientIdentity?
    private var shouldStayConnected: Bool = false
    private var transport: FramedTLSConnection?
    private var sessionTask: Task<Void, Never>?
    private var receiveWatchdogTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var handshakeCompleted: Bool = false
    private var isForegroundActive: Bool = false
    private var lastReceivedAt: Date = .distantPast
    private var readyWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]

    private static let backoffDelaysSeconds: [UInt64] = [1, 2, 4, 8, 15, 30]
    internal static let defaultReceiveWatchdogTimeoutSeconds: TimeInterval = 16.0
    private static let receiveWatchdogCheckIntervalSeconds: UInt64 = 4

    public init(
        connectTimeout: TimeInterval = 5.0,
        clientDeviceInfo: RemoteDeviceInfo = RemoteDeviceInfo(
            model: "iPhone",
            vendor: "Apple",
            unknown1: 1,
            unknown2: "1",
            packageName: "dev.moooyo.androidtvcontroller",
            appVersion: "1.0.0"
        )
    ) {
        self.connectTimeout = connectTimeout
        self.clientDeviceInfo = clientDeviceInfo
    }

    // MARK: - Connection Control

    /// Connects persistently to an already-paired Android TV on port 6466.
    public func connect(host: String, port: UInt16 = 6466, identity: ClientIdentity) {
        self.targetHost = host
        self.targetPort = port
        self.identity = identity
        self.shouldStayConnected = true
        startSessionLoop(initialAttempt: 0)
    }

    /// Cleanly disconnects and stops automatic reconnection.
    public func disconnect() {
        shouldStayConnected = false
        generation &+= 1
        stopReceiveWatchdog()
        sessionTask?.cancel()
        sessionTask = nil
        transport?.cancel()
        transport = nil
        handshakeCompleted = false
        lastReceivedAt = .distantPast
        resetLocalImeState()
        connectionState = .disconnected
        resolveReadyWaiters(false)
    }

    /// Enables or disables the foreground receive-liveness watchdog so silently stalled sockets
    /// recover promptly while the remote is on screen without waking the app in the background.
    public func setForegroundActive(_ active: Bool) {
        guard isForegroundActive != active else { return }
        isForegroundActive = active
        if active {
            if case .connected = connectionState {
                startReceiveWatchdog(generation: generation)
            }
        } else {
            stopReceiveWatchdog()
        }
    }

    /// Immediately resets any exponential backoff timer and reconnects (ideal when returning to foreground).
    /// When the app resumes after receiving no frames for >`staleThresholdSeconds`, forces a fresh TLS session
    /// instead of trusting a potentially half-open zombie TCP socket. Pass `.infinity` when resuming from
    /// brief `.inactive` overlays (e.g. notifications/sheets) so live TLS sockets are never reset mid-use.
    public func reconnectNow(staleThresholdSeconds: TimeInterval = 15.0) {
        guard shouldStayConnected, targetHost != nil, identity != nil else { return }
        switch connectionState {
        case .connecting:
            return
        case .connected:
            if Self.isReceiveStale(
                lastReceivedAt: lastReceivedAt,
                now: Date(),
                thresholdSeconds: staleThresholdSeconds
            ) {
                startSessionLoop(initialAttempt: 0)
            }
        case .disconnected, .reconnecting, .needsPairing:
            startSessionLoop(initialAttempt: 0)
        }
    }

    internal static func isReceiveStale(
        lastReceivedAt: Date,
        now: Date,
        thresholdSeconds: TimeInterval
    ) -> Bool {
        guard thresholdSeconds.isFinite else { return false }
        if thresholdSeconds <= 0 { return true }
        return now.timeIntervalSince(lastReceivedAt) > thresholdSeconds
    }

    // MARK: - Control APIs

    public func sendKey(_ key: RemoteKeyCode, direction: RemoteDirection = .short) async throws {
        let message = RemoteMessage(
            remoteKeyInject: RemoteKeyInject(keyCode: key, direction: direction)
        )
        guard direction == .short else {
            try await sendMessage(message)
            return
        }
        try await sendReliableMessage(message)
    }

    private func sendReliableMessage(
        _ message: RemoteMessage,
        connectTimeoutNanoseconds: UInt64 = 700_000_000
    ) async throws {
        if connectionState != .connected {
            reconnectNow(staleThresholdSeconds: 0)
            guard await waitForConnected(timeoutNanoseconds: connectTimeoutNanoseconds) else {
                throw RemoteClientError.notConnected
            }
        }

        do {
            try await sendMessage(message)
        } catch RemoteClientError.sendFailed, RemoteClientError.notConnected {
            // Recover transparently from a dead/zombie socket on the first tap after wake.
            guard shouldStayConnected, targetHost != nil, identity != nil else {
                throw RemoteClientError.notConnected
            }
            startSessionLoop(initialAttempt: 0)
            guard await waitForConnected(timeoutNanoseconds: connectTimeoutNanoseconds) else {
                throw RemoteClientError.notConnected
            }
            try await sendMessage(message)
        }
    }

    public func sendLongPressStart(_ key: RemoteKeyCode) async throws {
        try await sendKey(key, direction: .startLong)
    }

    public func sendLongPressEnd(_ key: RemoteKeyCode) async throws {
        try await sendKey(key, direction: .endLong)
    }

    /// Commits UTF-8 text into the currently focused Android TV text field via `RemoteImeBatchEdit`.
    public func sendText(_ text: String) async throws {
        let edit = RemoteEditInfo(
            textFieldStatus: RemoteImeObject(start: 0, end: 0, value: text)
        )
        let batch = RemoteImeBatchEdit(
            imeCounter: Int32(imeCounter),
            fieldCounter: Int32(fieldCounter),
            editInfo: [edit]
        )
        try await sendMessage(RemoteMessage(remoteImeBatchEdit: batch))
    }

    /// Replaces the entire text inside the currently focused Android TV text field with `newText`.
    public func replaceText(_ newText: String) async throws {
        let batch = makeReplaceTextBatch(newText)
        try await sendMessage(RemoteMessage(remoteImeBatchEdit: batch))
        imeText = newText
    }

    /// Atomically replaces text and triggers the field's declared IME editor action (`SEARCH`, `GO`, `DONE`, etc.)
    /// inside one `RemoteImeBatchEdit` frame, falling back to `KEYCODE_ENTER` only when the field has no IME action.
    public func submitText(_ newText: String) async throws {
        let (batch, needsEnterKeyFallback) = makeSubmitTextBatch(newText)
        try await sendMessage(RemoteMessage(remoteImeBatchEdit: batch))
        imeText = newText
        if needsEnterKeyFallback {
            try await sendKey(.enter, direction: .short)
        }
    }

    internal func makeReplaceTextBatch(_ newText: String) -> RemoteImeBatchEdit {
        let existingLen = Int32(imeText.utf16.count)
        let edit = RemoteEditInfo(
            textFieldStatus: RemoteImeObject(start: 0, end: existingLen, value: newText)
        )
        return RemoteImeBatchEdit(
            imeCounter: Int32(imeCounter),
            fieldCounter: Int32(fieldCounter),
            editInfo: [edit]
        )
    }

    internal func makeSubmitTextBatch(_ newText: String) -> (batch: RemoteImeBatchEdit, needsEnterKeyFallback: Bool) {
        let existingLen = Int32(imeText.utf16.count)
        var edits = [
            RemoteEditInfo(
                textFieldStatus: RemoteImeObject(start: 0, end: existingLen, value: newText)
            )
        ]
        if let action = resolvedEditorAction {
            edits.append(RemoteEditInfo(editorAction: RemoteImeAction(action: action)))
            return (
                RemoteImeBatchEdit(
                    imeCounter: Int32(imeCounter),
                    fieldCounter: Int32(fieldCounter),
                    editInfo: edits
                ),
                false
            )
        }
        return (
            RemoteImeBatchEdit(
                imeCounter: Int32(imeCounter),
                fieldCounter: Int32(fieldCounter),
                editInfo: edits
            ),
            true
        )
    }

    public func sendAppLink(_ appLink: String) async throws {
        let message = RemoteMessage(
            remoteAppLinkLaunchRequest: RemoteAppLinkLaunchRequest(appLink: appLink)
        )
        try await sendReliableMessage(message, connectTimeoutNanoseconds: 2_500_000_000)
    }

    public func sendPowerToggle() async throws {
        try await sendKey(.power, direction: .short)
    }

    public func sendWake() async throws {
        try await sendKey(.wakeup, direction: .short)
    }

    public func sendSleep() async throws {
        try await sendKey(.sleep, direction: .short)
    }

    public func clearLocalImeState() {
        imeActive = false
        if !imeCompletions.isEmpty { imeCompletions = [] }
    }

    private func resetLocalImeState() {
        if imeActive { imeActive = false }
        if !imeText.isEmpty { imeText = "" }
        if fieldCounter != 0 { fieldCounter = 0 }
        if imeCounter != 0 { imeCounter = 0 }
        if imeInputType != 0 { imeInputType = 0 }
        if imeOptions != 0 { imeOptions = 0 }
        if imeActionId != 0 { imeActionId = 0 }
        if !imeHintText.isEmpty { imeHintText = "" }
        if !imeCompletions.isEmpty { imeCompletions = [] }
    }

    // MARK: - Internal Session Loop

    private func startSessionLoop(initialAttempt: Int) {
        generation &+= 1
        let activeGen = generation
        stopReceiveWatchdog()
        sessionTask?.cancel()
        transport?.cancel()
        transport = nil
        handshakeCompleted = false
        lastReceivedAt = .distantPast

        sessionTask = Task { [weak self] in
            guard let self else { return }
            await self.runConnectionLoop(generation: activeGen, initialAttempt: initialAttempt)
        }
    }

    private func startReceiveWatchdog(generation activeGen: UInt64) {
        stopReceiveWatchdog()
        receiveWatchdogTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.generation == activeGen, self.isForegroundActive {
                try? await Task.sleep(nanoseconds: Self.receiveWatchdogCheckIntervalSeconds * 1_000_000_000)
                guard !Task.isCancelled,
                      self.generation == activeGen,
                      self.isForegroundActive,
                      case .connected = self.connectionState else {
                    break
                }
                if Self.isReceiveStale(
                    lastReceivedAt: self.lastReceivedAt,
                    now: Date(),
                    thresholdSeconds: Self.defaultReceiveWatchdogTimeoutSeconds
                ) {
                    self.startSessionLoop(initialAttempt: 0)
                    break
                }
            }
        }
    }

    private func stopReceiveWatchdog() {
        receiveWatchdogTask?.cancel()
        receiveWatchdogTask = nil
    }

    private func runConnectionLoop(generation activeGen: UInt64, initialAttempt: Int) async {
        var attempt = initialAttempt

        while shouldStayConnected && generation == activeGen && !Task.isCancelled {
            guard let host = targetHost, let identity else { break }

            connectionState = attempt == 0 ? .connecting : .reconnecting(attempt: attempt)
            handshakeCompleted = false

            do {
                let conn = try FramedTLSConnection(
                    host: host,
                    port: targetPort,
                    identity: identity,
                    queueLabel: "dev.moooyo.atvremotekit.remote"
                )
                self.transport = conn

                try await conn.connect(timeout: connectTimeout)
                try await readLoop(connection: conn, generation: activeGen)
            } catch {
                if Task.isCancelled || !shouldStayConnected || generation != activeGen {
                    break
                }
                if isTLSAuthRejection(error) {
                    transport?.cancel()
                    transport = nil
                    connectionState = .needsPairing
                    shouldStayConnected = false
                    resolveReadyWaiters(false)
                    return
                }
            }

            stopReceiveWatchdog()
            transport?.cancel()
            transport = nil
            resetLocalImeState()

            guard shouldStayConnected && generation == activeGen && !Task.isCancelled else {
                break
            }

            if handshakeCompleted {
                attempt = 1
            } else {
                attempt += 1
            }
            connectionState = .reconnecting(attempt: attempt)

            let delayIndex = min(max(0, attempt - 1), Self.backoffDelaysSeconds.count - 1)
            let delaySeconds = Self.backoffDelaysSeconds[delayIndex]
            try? await Task.sleep(nanoseconds: delaySeconds * 1_000_000_000)
        }

        if generation == activeGen && !shouldStayConnected && connectionState != .needsPairing {
            connectionState = .disconnected
        }
    }

    private func readLoop(connection: FramedTLSConnection, generation activeGen: UInt64) async throws {
        while shouldStayConnected && generation == activeGen && !Task.isCancelled {
            let frame = try await connection.receiveFrame()
            let message = try RemoteMessage(decoding: frame)
            try await handleIncomingMessage(message, on: connection)
        }
    }

    private func handleIncomingMessage(_ message: RemoteMessage, on connection: FramedTLSConnection) async throws {
        lastReceivedAt = Date()

        if let configure = message.remoteConfigure {
            tvDeviceInfo = configure.deviceInfo
            let reply = RemoteMessage(
                remoteConfigure: RemoteConfigure(code1: 622, deviceInfo: clientDeviceInfo)
            )
            try await connection.sendFrame(reply.encode())
        }

        if message.remoteSetActive != nil {
            let reply = RemoteMessage(remoteSetActive: RemoteSetActive(active: 622))
            try await connection.sendFrame(reply.encode())
            handshakeCompleted = true
            connectionState = .connected
            resolveReadyWaiters(true)
            if isForegroundActive {
                startReceiveWatchdog(generation: generation)
            }
        }

        if let ping = message.remotePingRequest {
            let pong = RemoteMessage(remotePingResponse: RemotePingResponse(val1: ping.val1))
            try await connection.sendFrame(pong.encode())
        }

        if let start = message.remoteStart {
            if isPoweredOn != start.started {
                isPoweredOn = start.started
            }
        }

        if let volume = message.remoteSetVolumeLevel {
            let newMax = Int(volume.volumeMax)
            let newLevel = Int(volume.volumeLevel)
            if volumeMax != newMax { volumeMax = newMax }
            if volumeLevel != newLevel { volumeLevel = newLevel }
            if isMuted != volume.volumeMuted { isMuted = volume.volumeMuted }
            onVolumeConfirmation?(newLevel, newMax, volume.volumeMuted)
        }

        applyIncomingImeMessage(message)
    }

    internal func applyIncomingImeMessage(_ message: RemoteMessage) {
        if let ime = message.remoteImeKeyInject {
            if let appInfo = ime.appInfo {
                let newCounter = Int(appInfo.counter)
                if imeCounter != newCounter {
                    imeCounter = newCounter
                    if !imeCompletions.isEmpty { imeCompletions = [] }
                }
                if imeInputType != appInfo.inputType { imeInputType = appInfo.inputType }
                if imeOptions != appInfo.imeOptions { imeOptions = appInfo.imeOptions }
                if imeActionId != appInfo.actionId { imeActionId = appInfo.actionId }
                if imeHintText != appInfo.hintText { imeHintText = appInfo.hintText }
                if !appInfo.appPackage.isEmpty && currentAppPackage != appInfo.appPackage {
                    currentAppPackage = appInfo.appPackage
                }
                let displayLabel = !appInfo.label.isEmpty ? appInfo.label : appInfo.hintText
                if !displayLabel.isEmpty && currentAppLabel != displayLabel {
                    currentAppLabel = displayLabel
                }
            }
            if let tf = ime.textFieldStatus {
                let newFieldCounter = Int(tf.counterField)
                if fieldCounter != newFieldCounter { fieldCounter = newFieldCounter }
                if imeText != tf.value { imeText = tf.value }
            } else {
                if fieldCounter != 0 { fieldCounter = 0 }
                if !imeText.isEmpty { imeText = "" }
                if imeInputType != 0 { imeInputType = 0 }
                if imeOptions != 0 { imeOptions = 0 }
                if imeActionId != 0 { imeActionId = 0 }
                if !imeHintText.isEmpty { imeHintText = "" }
                if !imeCompletions.isEmpty { imeCompletions = [] }
            }
        }

        if let imeShow = message.remoteImeShowWindow {
            if imeShow.shown {
                if !imeActive { imeActive = true }
                imeShowGeneration &+= 1
            } else {
                if imeActive { imeActive = false }
                if !imeCompletions.isEmpty { imeCompletions = [] }
            }
        }

        if let update = message.remoteImeTextFieldUpdate,
           let tf = update.textFieldStatus {
            let newFieldCounter = Int(tf.counterField)
            if fieldCounter != newFieldCounter { fieldCounter = newFieldCounter }
            if imeText != tf.value { imeText = tf.value }
        }

        if let completionsMsg = message.remoteImeCompletions {
            let msgCounter = Int(completionsMsg.counter)
            if msgCounter == 0 || imeCounter == 0 || msgCounter == imeCounter {
                let filtered = completionsMsg.completions.filter { !$0.displayText.isEmpty }
                if imeCompletions != filtered {
                    imeCompletions = filtered
                }
            }
        }
    }

    private func waitForConnected(timeoutNanoseconds: UInt64) async -> Bool {
        if case .connected = connectionState { return true }
        guard shouldStayConnected, targetHost != nil, identity != nil else { return false }

        let waiterID = UUID()
        return await withCheckedContinuation { continuation in
            readyWaiters[waiterID] = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                guard let self, let pending = self.readyWaiters.removeValue(forKey: waiterID) else { return }
                pending.resume(returning: self.connectionState == .connected)
            }
        }
    }

    private func resolveReadyWaiters(_ connected: Bool) {
        let waiters = readyWaiters.values
        readyWaiters.removeAll()
        for continuation in waiters {
            continuation.resume(returning: connected)
        }
    }

    private func sendMessage(_ message: RemoteMessage) async throws {
        guard case .connected = connectionState, let transport else {
            if case .needsPairing = connectionState {
                throw RemoteClientError.needsPairing
            }
            throw RemoteClientError.notConnected
        }
        do {
            try await transport.sendFrame(message.encode())
        } catch {
            throw RemoteClientError.sendFailed(error.localizedDescription)
        }
    }

    private func isTLSAuthRejection(_ error: Error) -> Bool {
        if let nwError = error as? NWError, case .tls(let osStatus) = nwError {
            // Security.framework TLS peer certificate / handshake alert status codes.
            switch osStatus {
            case errSSLPeerBadCert,
                 errSSLPeerUnsupportedCert,
                 errSSLPeerCertRevoked,
                 errSSLPeerCertExpired,
                 errSSLPeerCertUnknown,
                 errSSLPeerUnknownCA,
                 errSSLPeerAccessDenied,
                 errSSLPeerHandshakeFail,
                 errSSLBadCert,
                 errSSLXCertChainInvalid:
                return true
            default:
                return false
            }
        }
        return false
    }
}

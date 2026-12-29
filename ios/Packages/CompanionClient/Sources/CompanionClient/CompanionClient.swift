import Foundation

public enum CompanionConnectionState: Sendable, Equatable {
    case disconnected
    case connecting
    case connected
    case reconnecting(attempt: Int)
    case unauthorized
}

public enum CompanionError: Error, Sendable, Equatable, LocalizedError {
    case invalidURL(String)
    case missingToken
    case unauthorized
    case invalidOrExpiredCode
    case httpStatus(Int, String?)
    case decodingFailed(String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return String(localized: "Invalid companion URL: \(raw)", bundle: .module)
        case .missingToken:
            return String(localized: "Companion bearer token is required for this endpoint.", bundle: .module)
        case .unauthorized:
            return String(localized: "Companion rejected bearer token (HTTP 401).", bundle: .module)
        case .invalidOrExpiredCode:
            return String(localized: "Companion pairing code is invalid or expired.", bundle: .module)
        case .httpStatus(let code, let body):
            if let body, !body.isEmpty {
                return String(localized: "Companion HTTP error \(code): \(body).", bundle: .module)
            }
            return String(localized: "Companion HTTP error \(code).", bundle: .module)
        case .decodingFailed(let detail):
            return String(localized: "Failed to decode companion payload: \(detail)", bundle: .module)
        case .networkError(let detail):
            return String(localized: "Companion network error: \(detail)", bundle: .module)
        }
    }
}

/// HTTP + WebSocket client for the Tx5Companion local service (`protocol/companion-api.md`).
@MainActor
@Observable
public final class CompanionClient {
    // MARK: - Observable State

    public private(set) var connectionState: CompanionConnectionState = .disconnected
    public private(set) var nowPlaying: NowPlayingState = .idle
    public private(set) var audioOutput: AudioOutputState = .hdmiDefault
    public private(set) var apps: [TVAppItem] = []
    public private(set) var lastPongAt: Date?
    @ObservationIgnored
    public var onVolumeUpdate: (@MainActor (_ level: Int, _ max: Int, _ muted: Bool) -> Void)?

    // MARK: - Endpoint Configuration

    public private(set) var host: String
    public private(set) var port: UInt16
    public var token: String?

    private let session: URLSession
    private let ownsSession: Bool
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    // MARK: - WebSocket Lifecycle

    private var wsTask: URLSessionWebSocketTask?
    private var wsLoopTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var shouldStayConnected: Bool = false
    private var isForegroundActive: Bool = false
    private var generation: UInt64 = 0
    private var lastReceivedAt: Date = .distantPast
    private var lastSentAt: Date = .distantPast
    private var pendingPingSentAt: Date?

    private static let backoffDelaysSeconds: [UInt64] = [1, 2, 4, 8, 15, 30]
    internal static let foregroundKeepaliveIntervalSeconds: TimeInterval = 3.0
    internal static let backgroundKeepaliveIntervalSeconds: TimeInterval = 15.0
    internal static let keepalivePongTimeoutSeconds: TimeInterval = 3.0

    public init(
        host: String,
        port: UInt16 = 8766,
        token: String? = nil,
        timeoutInterval: TimeInterval = 5.0,
        session: URLSession? = nil
    ) {
        self.host = host
        self.port = port
        self.token = token
        if let session {
            self.session = session
            self.ownsSession = false
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = timeoutInterval
            config.timeoutIntervalForResource = max(timeoutInterval * 2, 10.0)
            config.waitsForConnectivity = false
            self.session = URLSession(configuration: config)
            self.ownsSession = true
        }
    }

    deinit {
        if ownsSession {
            session.finishTasksAndInvalidate()
        }
    }

    public func updateEndpoint(host: String, port: UInt16 = 8766, token: String? = nil) {
        self.host = host
        self.port = port
        if let token {
            self.token = token
        }
    }

    // MARK: - URL Builders

    public func artworkURL(hash: String? = nil) -> URL? {
        var components = baseHTTPComponents(path: "/api/media/artwork")
        if let hash, !hash.isEmpty {
            components.queryItems = [URLQueryItem(name: "hash", value: hash)]
        }
        return components.url
    }

    public func appIconURL(packageName: String) -> URL? {
        let encoded = packageName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? packageName
        return baseHTTPComponents(path: "/api/apps/\(encoded)/icon").url
    }

    public func authorizedRequest(for url: URL) throws -> URLRequest {
        guard let token, !token.isEmpty else {
            throw CompanionError.missingToken
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    // MARK: - HTTP API

    public func health() async throws -> CompanionHealth {
        try await sendHTTP(method: "GET", path: "/api/health", requiresAuth: false)
    }

    public func startPairing(clientName: String = "Orchard Remote") async throws -> PairStartResponse {
        try await sendHTTP(
            method: "POST",
            path: "/api/pair/start",
            body: PairStartRequest(clientName: clientName),
            requiresAuth: false
        )
    }

    public func confirmPairing(
        challengeId: String,
        code: String,
        clientName: String = "Orchard Remote"
    ) async throws -> PairConfirmResponse {
        let body = PairConfirmRequest(challengeId: challengeId, code: code, clientName: clientName)
        do {
            let response: PairConfirmResponse = try await sendHTTP(
                method: "POST",
                path: "/api/pair/confirm",
                body: body,
                requiresAuth: false
            )
            self.token = response.token
            return response
        } catch CompanionError.unauthorized {
            throw CompanionError.invalidOrExpiredCode
        }
    }

    public func fetchState() async throws -> NowPlayingState {
        let state: NowPlayingState = try await sendHTTP(method: "GET", path: "/api/state", requiresAuth: true)
        if self.nowPlaying != state {
            self.nowPlaying = state
        }
        return state
    }

    public func fetchApps() async throws -> [TVAppItem] {
        let response: TVAppsResponse = try await sendHTTP(method: "GET", path: "/api/apps", requiresAuth: true)
        if self.apps != response.apps {
            self.apps = response.apps
        }
        return response.apps
    }

    public func fetchArtworkData(hash: String? = nil) async throws -> Data? {
        guard let url = artworkURL(hash: hash) else {
            throw CompanionError.invalidURL("/api/media/artwork")
        }
        let request = try authorizedRequest(for: url)
        let (data, response) = try await performDataRequest(request)
        if response.statusCode == 404 {
            return nil
        }
        try validateHTTPResponse(response, data: data)
        return data
    }

    public func fetchAppIconData(packageName: String) async throws -> Data? {
        guard let url = appIconURL(packageName: packageName) else {
            throw CompanionError.invalidURL("/api/apps/\(packageName)/icon")
        }
        let request = try authorizedRequest(for: url)
        let (data, response) = try await performDataRequest(request)
        if response.statusCode == 404 {
            return nil
        }
        try validateHTTPResponse(response, data: data)
        return data
    }

    public func launchApp(packageName: String) async throws -> CompanionActionResponse {
        struct Payload: Encodable { let packageName: String }
        return try await sendHTTP(
            method: "POST",
            path: "/api/apps/launch",
            body: Payload(packageName: packageName),
            requiresAuth: true
        )
    }

    public func seek(positionMs: Int64) async throws -> CompanionActionResponse {
        struct Payload: Encodable { let positionMs: Int64 }
        return try await sendHTTP(
            method: "POST",
            path: "/api/media/seek",
            body: Payload(positionMs: positionMs),
            requiresAuth: true
        )
    }

    public func seekRelative(deltaMs: Int64) async throws -> CompanionActionResponse {
        struct Payload: Encodable { let deltaMs: Int64 }
        return try await sendHTTP(
            method: "POST",
            path: "/api/media/seek-relative",
            body: Payload(deltaMs: deltaMs),
            requiresAuth: true
        )
    }

    public func mediaAction(_ action: CompanionMediaAction) async throws -> CompanionActionResponse {
        struct Payload: Encodable { let action: CompanionMediaAction }
        return try await sendHTTP(
            method: "POST",
            path: "/api/media/action",
            body: Payload(action: action),
            requiresAuth: true
        )
    }

    public func setPlaybackSpeed(_ speed: Double) async throws -> CompanionActionResponse {
        struct Payload: Encodable { let speed: Double }
        return try await sendHTTP(
            method: "POST",
            path: "/api/media/speed",
            body: Payload(speed: speed),
            requiresAuth: true
        )
    }

    public func skipToQueueItem(_ queueId: Int64) async throws -> CompanionActionResponse {
        struct Payload: Encodable { let queueId: Int64 }
        return try await sendHTTP(
            method: "POST",
            path: "/api/media/queue-skip",
            body: Payload(queueId: queueId),
            requiresAuth: true
        )
    }

    public func sendCustomAction(_ action: String) async throws -> CompanionActionResponse {
        struct Payload: Encodable { let action: String }
        return try await sendHTTP(
            method: "POST",
            path: "/api/media/custom-action",
            body: Payload(action: action),
            requiresAuth: true
        )
    }

    public func fetchVolume() async throws -> VolumeStatusResponse {
        try await sendHTTP(method: "GET", path: "/api/system/volume", requiresAuth: true)
    }

    public func fetchRemotePairingPin() async throws -> String? {
        struct PinResponse: Decodable { let pin: String? }
        let resp: PinResponse = try await sendHTTP(method: "GET", path: "/api/system/remote-pin", requiresAuth: true)
        return resp.pin
    }

    @discardableResult
    public func adjustVolume(_ action: CompanionVolumeAction) async throws -> VolumeStatusResponse {
        struct Payload: Encodable { let action: CompanionVolumeAction }
        return try await sendHTTP(
            method: "POST",
            path: "/api/system/volume",
            body: Payload(action: action),
            requiresAuth: true
        )
    }

    @discardableResult
    public func setVolume(_ volume: Int, showUi: Bool = true) async throws -> VolumeStatusResponse {
        struct Payload: Encodable {
            let action: String
            let volume: Int
            let showUi: Bool
        }
        return try await sendHTTP(
            method: "POST",
            path: "/api/system/volume",
            body: Payload(action: "set", volume: volume, showUi: showUi),
            requiresAuth: true
        )
    }

    public func fetchPowerMode() async throws -> PowerModeStatusResponse {
        try await sendHTTP(method: "GET", path: "/api/system/power-mode", requiresAuth: true)
    }

    @discardableResult
    public func setPowerMode(_ mode: CompanionPowerMode) async throws -> PowerModeStatusResponse {
        struct Payload: Encodable { let mode: CompanionPowerMode }
        return try await sendHTTP(
            method: "POST",
            path: "/api/system/power-mode",
            body: Payload(mode: mode),
            requiresAuth: true
        )
    }

    @discardableResult
    public func fetchAudioOutput() async throws -> AudioOutputState {
        let state: AudioOutputState = try await sendHTTP(
            method: "GET",
            path: "/api/system/audio-output",
            requiresAuth: true
        )
        if self.audioOutput != state {
            self.audioOutput = state
        }
        return state
    }

    @discardableResult
    public func performAudioOutputAction(
        _ action: CompanionAudioOutputAction,
        address: String? = nil,
        deviceName: String? = nil,
        muteOnDisconnect: Bool? = nil,
        autoReconnectEnabled: Bool? = nil,
        autoDisconnectOnSleep: Bool? = nil
    ) async throws -> AudioOutputActionResponse {
        struct Payload: Encodable {
            let action: CompanionAudioOutputAction
            let address: String?
            let deviceName: String?
            let muteOnDisconnect: Bool?
            let autoReconnectEnabled: Bool?
            let autoDisconnectOnSleep: Bool?
        }
        let resp: AudioOutputActionResponse = try await sendHTTP(
            method: "POST",
            path: "/api/system/audio-output",
            body: Payload(
                action: action,
                address: address,
                deviceName: deviceName,
                muteOnDisconnect: muteOnDisconnect,
                autoReconnectEnabled: autoReconnectEnabled,
                autoDisconnectOnSleep: autoDisconnectOnSleep
            ),
            requiresAuth: true
        )
        if self.audioOutput != resp.state {
            self.audioOutput = resp.state
        }
        return resp
    }

    // MARK: - Fast WebSocket Commands with Automatic HTTP Fallback

    /// Sends a command over the active WebSocket for lowest latency, falling back to the equivalent
    /// HTTP endpoint if the WebSocket is disconnected or fails to transmit.
    @discardableResult
    public func sendCommandWithFallback(_ command: CompanionClientCommand) async throws -> CompanionActionResponse {
        if case .connected = connectionState, let wsTask {
            do {
                try await sendWebSocketCommand(command, over: wsTask)
                return CompanionActionResponse(ok: true, handled: nil, targetPositionMs: nil)
            } catch {
                // Fall through to HTTP fallback.
            }
        }

        switch command {
        case .seek(let positionMs):
            return try await seek(positionMs: positionMs)
        case .seekRelative(let deltaMs):
            return try await seekRelative(deltaMs: deltaMs)
        case .mediaAction(let action):
            return try await mediaAction(action)
        case .setSpeed(let speed):
            return try await setPlaybackSpeed(speed)
        case .skipQueueItem(let queueId):
            return try await skipToQueueItem(queueId)
        case .customAction(let action):
            return try await sendCustomAction(action)
        case .launchApp(let packageName):
            return try await launchApp(packageName: packageName)
        case .setVolume(let volume, let showUi):
            _ = try await setVolume(volume, showUi: showUi)
            return CompanionActionResponse(ok: true)
        case .ping:
            _ = try await health()
            return CompanionActionResponse(ok: true)
        }
    }

    public func fastSetVolume(_ volume: Int, showUi: Bool = true) async throws {
        _ = try await sendCommandWithFallback(.setVolume(volume: volume, showUi: showUi))
    }

    public func fastSeek(positionMs: Int64) async throws {
        _ = try await sendCommandWithFallback(.seek(positionMs: positionMs))
    }

    @discardableResult
    public func fastSeekRelative(deltaMs: Int64) async throws -> CompanionActionResponse {
        try await sendCommandWithFallback(.seekRelative(deltaMs: deltaMs))
    }

    public func fastMediaAction(_ action: CompanionMediaAction) async throws {
        _ = try await sendCommandWithFallback(.mediaAction(action))
    }

    @discardableResult
    public func fastSetPlaybackSpeed(_ speed: Double) async throws -> CompanionActionResponse {
        try await sendCommandWithFallback(.setSpeed(speed: speed))
    }

    @discardableResult
    public func fastSkipToQueueItem(_ queueId: Int64) async throws -> CompanionActionResponse {
        try await sendCommandWithFallback(.skipQueueItem(queueId: queueId))
    }

    @discardableResult
    public func fastSendCustomAction(_ action: String) async throws -> CompanionActionResponse {
        try await sendCommandWithFallback(.customAction(action: action))
    }

    public func fastLaunchApp(packageName: String) async throws {
        _ = try await sendCommandWithFallback(.launchApp(packageName: packageName))
    }

    // MARK: - WebSocket Connection Lifecycle

    public func connectWebSocket() {
        shouldStayConnected = true
        startWebSocketLoop(initialAttempt: 0)
    }

    public func disconnectWebSocket() {
        shouldStayConnected = false
        generation &+= 1
        pingTask?.cancel()
        pingTask = nil
        wsLoopTask?.cancel()
        wsLoopTask = nil
        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil
        pendingPingSentAt = nil
        lastReceivedAt = .distantPast
        lastSentAt = .distantPast
        connectionState = .disconnected
    }

    /// Switches between a short foreground keepalive (prevents TV Wi-Fi power-save stalls and detects
    /// dead sockets quickly) and a relaxed background keepalive interval.
    public func setForegroundActive(_ active: Bool) {
        guard isForegroundActive != active else { return }
        isForegroundActive = active
        if case .connected = connectionState, let wsTask {
            startKeepalivePingLoop(for: wsTask, generation: generation)
        }
    }

    public func reconnectWebSocketNow(staleThresholdSeconds: TimeInterval = 15.0) {
        guard shouldStayConnected else { return }
        switch connectionState {
        case .connecting:
            return
        case .connected:
            if staleThresholdSeconds.isFinite && Date().timeIntervalSince(lastReceivedAt) > staleThresholdSeconds {
                startWebSocketLoop(initialAttempt: 0)
            }
        case .disconnected, .reconnecting, .unauthorized:
            startWebSocketLoop(initialAttempt: 0)
        }
    }

    internal enum KeepaliveDecision: Equatable, Sendable {
        case sleep(TimeInterval)
        case sendPing
        case timedOut
    }

    internal static func evaluateKeepalive(
        isForegroundActive: Bool,
        lastSentAt: Date,
        lastReceivedAt: Date,
        pendingPingSentAt: Date?,
        now: Date
    ) -> KeepaliveDecision {
        if let pingSentAt = pendingPingSentAt {
            let elapsed = now.timeIntervalSince(pingSentAt)
            if elapsed >= keepalivePongTimeoutSeconds {
                return .timedOut
            }
            return .sleep(max(0.05, keepalivePongTimeoutSeconds - elapsed))
        }

        let interval = isForegroundActive ? foregroundKeepaliveIntervalSeconds : backgroundKeepaliveIntervalSeconds
        let latestActivity = max(lastSentAt, lastReceivedAt)
        if latestActivity == .distantPast {
            return .sendPing
        }
        let idle = now.timeIntervalSince(latestActivity)
        if idle >= interval - 0.05 {
            return .sendPing
        }
        return .sleep(max(0.05, interval - idle))
    }

    private func startWebSocketLoop(initialAttempt: Int) {
        generation &+= 1
        let activeGen = generation
        pingTask?.cancel()
        pingTask = nil
        wsLoopTask?.cancel()
        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil
        pendingPingSentAt = nil
        lastReceivedAt = .distantPast
        lastSentAt = .distantPast

        wsLoopTask = Task { [weak self] in
            guard let self else { return }
            await self.runWebSocketLoop(generation: activeGen, initialAttempt: initialAttempt)
        }
    }

    private func runWebSocketLoop(generation activeGen: UInt64, initialAttempt: Int) async {
        var attempt = initialAttempt

        while shouldStayConnected && generation == activeGen && !Task.isCancelled {
            guard let token, !token.isEmpty else {
                connectionState = .unauthorized
                shouldStayConnected = false
                return
            }

            connectionState = attempt == 0 ? .connecting : .reconnecting(attempt: attempt)

            guard let url = webSocketURL(token: token) else {
                connectionState = .disconnected
                return
            }

            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

            let task = session.webSocketTask(with: request)
            self.wsTask = task
            task.resume()

            var receivedAnyMessage = false

            do {
                // Verify the socket handshake by sending an immediate ping and reading events.
                let handshakeSentAt = Date()
                pendingPingSentAt = handshakeSentAt
                try await sendWebSocketCommand(.ping, over: task)
                connectionState = .connected
                startKeepalivePingLoop(for: task, generation: activeGen)

                while shouldStayConnected && generation == activeGen && !Task.isCancelled {
                    let message = try await task.receive()
                    receivedAnyMessage = true
                    lastReceivedAt = Date()
                    pendingPingSentAt = nil
                    handleWebSocketMessage(message)
                }
            } catch {
                pingTask?.cancel()
                pingTask = nil
                pendingPingSentAt = nil

                if Task.isCancelled || !shouldStayConnected || generation != activeGen {
                    break
                }

                if let httpResp = task.response as? HTTPURLResponse, httpResp.statusCode == 401 {
                    task.cancel(with: .policyViolation, reason: nil)
                    wsTask = nil
                    connectionState = .unauthorized
                    shouldStayConnected = false
                    return
                }
            }

            pingTask?.cancel()
            pingTask = nil
            pendingPingSentAt = nil
            task.cancel(with: .goingAway, reason: nil)
            wsTask = nil

            guard shouldStayConnected && generation == activeGen && !Task.isCancelled else {
                break
            }

            attempt = receivedAnyMessage ? 1 : (attempt + 1)
            connectionState = .reconnecting(attempt: attempt)

            let delayIndex = min(max(0, attempt - 1), Self.backoffDelaysSeconds.count - 1)
            let delaySeconds = Self.backoffDelaysSeconds[delayIndex]
            try? await Task.sleep(nanoseconds: delaySeconds * 1_000_000_000)
        }

        if generation == activeGen && !shouldStayConnected && connectionState != .unauthorized {
            connectionState = .disconnected
        }
    }

    private func startKeepalivePingLoop(for task: URLSessionWebSocketTask, generation activeGen: UInt64) {
        pingTask?.cancel()
        pingTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.generation == activeGen {
                let now = Date()
                switch Self.evaluateKeepalive(
                    isForegroundActive: self.isForegroundActive,
                    lastSentAt: self.lastSentAt,
                    lastReceivedAt: self.lastReceivedAt,
                    pendingPingSentAt: self.pendingPingSentAt,
                    now: now
                ) {
                case .sleep(let delaySeconds):
                    let nanos = UInt64(max(0.05, delaySeconds) * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: nanos)
                case .sendPing:
                    self.pendingPingSentAt = now
                    do {
                        try await self.sendWebSocketCommand(.ping, over: task)
                    } catch {
                        task.cancel(with: .abnormalClosure, reason: nil)
                        return
                    }
                case .timedOut:
                    task.cancel(with: .abnormalClosure, reason: nil)
                    return
                }
            }
        }
    }

    private func sendWebSocketCommand(
        _ command: CompanionClientCommand,
        over task: URLSessionWebSocketTask
    ) async throws {
        let data = try encoder.encode(command)
        guard let text = String(data: data, encoding: .utf8) else {
            throw CompanionError.decodingFailed("Failed to serialize command to UTF-8.")
        }
        try await task.send(.string(text))
        lastSentAt = Date()
    }

    private func handleWebSocketMessage(_ message: URLSessionWebSocketTask.Message) {
        let data: Data?
        switch message {
        case .string(let text):
            data = Data(text.utf8)
        case .data(let raw):
            data = raw
        @unknown default:
            data = nil
        }

        guard let data,
              let envelope = try? decoder.decode(CompanionServerEnvelope.self, from: data) else {
            return
        }

        switch envelope.event {
        case .nowPlaying(let state):
            if self.nowPlaying != state {
                self.nowPlaying = state
            }
        case .audioOutput(let audioState):
            if self.audioOutput != audioState {
                self.audioOutput = audioState
            }
        case .volume(let level, let maxLevel, let muted):
            onVolumeUpdate?(level, maxLevel, muted)
        case .pong:
            self.lastPongAt = Date()
        case .unknown:
            break
        }
    }

    // MARK: - HTTP Internals

    private func baseHTTPComponents(path: String) -> URLComponents {
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = Int(port)
        components.path = path
        return components
    }

    private func webSocketURL(token: String) -> URL? {
        var components = URLComponents()
        components.scheme = "ws"
        components.host = host
        components.port = Int(port)
        components.path = "/ws"
        components.queryItems = [URLQueryItem(name: "token", value: token)]
        return components.url
    }

    private func sendHTTP<Response: Decodable>(
        method: String,
        path: String,
        requiresAuth: Bool
    ) async throws -> Response {
        try await sendHTTP(method: method, path: path, bodyData: nil, requiresAuth: requiresAuth)
    }

    private func sendHTTP<Body: Encodable, Response: Decodable>(
        method: String,
        path: String,
        body: Body,
        requiresAuth: Bool
    ) async throws -> Response {
        let bodyData = try encoder.encode(body)
        return try await sendHTTP(method: method, path: path, bodyData: bodyData, requiresAuth: requiresAuth)
    }

    private func sendHTTP<Response: Decodable>(
        method: String,
        path: String,
        bodyData: Data?,
        requiresAuth: Bool
    ) async throws -> Response {
        guard let url = baseHTTPComponents(path: path).url else {
            throw CompanionError.invalidURL(path)
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        if requiresAuth {
            guard let token, !token.isEmpty else {
                throw CompanionError.missingToken
            }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let bodyData {
            request.httpBody = bodyData
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await performDataRequest(request)
        try validateHTTPResponse(response, data: data)

        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw CompanionError.decodingFailed(error.localizedDescription)
        }
    }

    private func performDataRequest(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let rawResponse: URLResponse
        do {
            (data, rawResponse) = try await session.data(for: request)
        } catch {
            throw CompanionError.networkError(error.localizedDescription)
        }

        guard let httpResponse = rawResponse as? HTTPURLResponse else {
            throw CompanionError.networkError("Non-HTTP response received.")
        }
        return (data, httpResponse)
    }

    private func validateHTTPResponse(_ response: HTTPURLResponse, data: Data) throws {
        if response.statusCode == 401 {
            throw CompanionError.unauthorized
        }
        guard (200...299).contains(response.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8)
            throw CompanionError.httpStatus(response.statusCode, bodyText)
        }
    }
}

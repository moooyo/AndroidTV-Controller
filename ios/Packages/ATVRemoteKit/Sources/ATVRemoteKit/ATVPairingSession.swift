import Foundation
import Network
import Security
import os

// MARK: - Internal TLS Framed Transport Helper

struct SendableCertificate: @unchecked Sendable {
    let value: SecCertificate
}

final class FramedTLSConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let peerCertificateBox = OSAllocatedUnfairLock<SendableCertificate?>(initialState: nil)
    private let accumulatorBox = OSAllocatedUnfairLock<FrameAccumulator>(initialState: FrameAccumulator())

    init(
        host: String,
        port: UInt16,
        identity: ClientIdentity,
        queueLabel: String
    ) throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw PairingError.connectionFailed("Invalid port \(port).")
        }

        let secIdentity = try identity.makeTLSIdentity()
        let queue = DispatchQueue(label: queueLabel)
        self.queue = queue

        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, secIdentity)
        sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv12)

        let certBox = self.peerCertificateBox
        sec_protocol_options_set_verify_block(
            tlsOptions.securityProtocolOptions,
            { _, secTrust, verifyComplete in
                let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
                if let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                   let leaf = chain.first {
                    certBox.withLock { $0 = SendableCertificate(value: leaf) }
                }
                verifyComplete(true)
            },
            queue
        )

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 10
        tcpOptions.keepaliveInterval = 3
        tcpOptions.keepaliveCount = 3

        let parameters = NWParameters(tls: tlsOptions, tcp: tcpOptions)
        self.connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: parameters)
    }

    var peerCertificate: SecCertificate? {
        peerCertificateBox.withLock { $0?.value }
    }

    func connect(timeout: TimeInterval) async throws {
        let stateContinuation = OSAllocatedUnfairLock<CheckedContinuation<Void, Error>?>(initialState: nil)
        let timeoutNanos = UInt64(max(0.1, timeout) * 1_000_000_000)

        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: timeoutNanos)
            guard !Task.isCancelled else { return }
            let cont = stateContinuation.withLock { box -> CheckedContinuation<Void, Error>? in
                defer { box = nil }
                return box
            }
            if let cont {
                self?.connection.cancel()
                cont.resume(throwing: PairingError.connectionTimedOut)
            }
        }
        defer { timeoutTask.cancel() }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                stateContinuation.withLock { $0 = continuation }

                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        let cont = stateContinuation.withLock { box -> CheckedContinuation<Void, Error>? in
                            defer { box = nil }
                            return box
                        }
                        cont?.resume()
                    case .failed(let error):
                        let cont = stateContinuation.withLock { box -> CheckedContinuation<Void, Error>? in
                            defer { box = nil }
                            return box
                        }
                        cont?.resume(throwing: error)
                    case .cancelled:
                        let cont = stateContinuation.withLock { box -> CheckedContinuation<Void, Error>? in
                            defer { box = nil }
                            return box
                        }
                        cont?.resume(throwing: PairingError.cancelled)
                    default:
                        break
                    }
                }

                connection.start(queue: queue)
            }
        } onCancel: {
            timeoutTask.cancel()
            connection.cancel()
        }
    }

    func setDisconnectHandler(_ handler: @escaping @Sendable (NWError?) -> Void) {
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed(let error):
                handler(error)
            case .cancelled:
                handler(nil)
            default:
                break
            }
        }
    }

    func sendFrame(_ payload: Data) async throws {
        let framed = ProtoFraming.encodeFrame(payload)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: framed, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    func receiveFrame() async throws -> Data {
        while true {
            if let buffered = try accumulatorBox.withLock({ try $0.nextFrame() }) {
                return buffered
            }

            let chunk: Data = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                    } else if isComplete {
                        continuation.resume(throwing: ProtoWireError.unexpectedEOF)
                    } else {
                        continuation.resume(returning: Data())
                    }
                }
            }

            if !chunk.isEmpty {
                accumulatorBox.withLock { $0.append(chunk) }
            }
        }
    }

    func cancel() {
        connection.stateUpdateHandler = nil
        connection.cancel()
    }
}

// MARK: - Pairing State & Session

public enum PairingState: Sendable, Equatable {
    case idle
    case connecting
    case awaitingPin(serverName: String)
    case verifyingPin
    case paired(serverName: String)
    case failed(String)
}

/// Manages the Android TV Remote Protocol v2 PIN pairing flow over TLS on TCP port 6467.
@MainActor
@Observable
public final class ATVPairingSession {
    public private(set) var state: PairingState = .idle

    private let identity: ClientIdentity
    private let connectTimeout: TimeInterval
    private var transport: FramedTLSConnection?
    private var serverKey: RSAPublicKey?
    private var serverName: String = ""

    public init(identity: ClientIdentity, connectTimeout: TimeInterval = 5.0) {
        self.identity = identity
        self.connectTimeout = connectTimeout
    }

    /// Connects to the TV on port 6467 and negotiates configuration until the TV displays the 6-char hex PIN.
    /// Returns the `serverName` advertised by the TV in `PairingRequestAck`.
    @discardableResult
    public func start(
        host: String,
        port: UInt16 = 6467,
        clientName: String = "Orchard Remote",
        serviceName: String = "dev.moooyo.androidtvcontroller"
    ) async throws -> String {
        cancel()
        state = .connecting

        do {
            let conn = try FramedTLSConnection(
                host: host,
                port: port,
                identity: identity,
                queueLabel: "dev.moooyo.atvremotekit.pairing"
            )
            self.transport = conn

            try await conn.connect(timeout: connectTimeout)

            guard let peerCert = conn.peerCertificate else {
                throw PairingError.missingServerCertificate
            }
            let extractedServerKey = try RSAPublicKey.extract(fromCertificate: peerCert)
            self.serverKey = extractedServerKey

            // Step 1: PairingRequest -> PairingRequestAck
            let requestMsg = PairingMessage(
                protocolVersion: 2,
                status: .ok,
                pairingRequest: PairingRequest(serviceName: serviceName, clientName: clientName)
            )
            try await conn.sendFrame(requestMsg.encode())

            let requestAckMsg = try await readPairingMessage(from: conn)
            try validateStatus(requestAckMsg)
            guard let requestAck = requestAckMsg.pairingRequestAck else {
                throw PairingError.unexpectedMessage("Expected PairingRequestAck.")
            }
            self.serverName = requestAck.serverName

            // Step 2: PairingOption (HEXADECIMAL, length 6, ROLE_TYPE_INPUT) -> PairingOption
            let hexEncoding = PairingEncoding(type: .hexadecimal, symbolLength: 6)
            let optionMsg = PairingMessage(
                protocolVersion: 2,
                status: .ok,
                pairingOption: PairingOption(
                    inputEncodings: [hexEncoding],
                    outputEncodings: [],
                    preferredRole: .input
                )
            )
            try await conn.sendFrame(optionMsg.encode())

            let serverOptionMsg = try await readPairingMessage(from: conn)
            try validateStatus(serverOptionMsg)
            guard serverOptionMsg.pairingOption != nil else {
                throw PairingError.unexpectedMessage("Expected PairingOption.")
            }

            // Step 3: PairingConfiguration -> PairingConfigurationAck (TV now shows 6-char hex PIN)
            let configMsg = PairingMessage(
                protocolVersion: 2,
                status: .ok,
                pairingConfiguration: PairingConfiguration(
                    encoding: hexEncoding,
                    clientRole: .input
                )
            )
            try await conn.sendFrame(configMsg.encode())

            let configAckMsg = try await readPairingMessage(from: conn)
            try validateStatus(configAckMsg)
            guard configAckMsg.pairingConfigurationAck != nil else {
                throw PairingError.unexpectedMessage("Expected PairingConfigurationAck.")
            }

            state = .awaitingPin(serverName: requestAck.serverName)
            return requestAck.serverName
        } catch {
            let pairingError = mapError(error)
            teardown()
            state = .failed(pairingError.localizedDescription)
            throw pairingError
        }
    }

    /// Validates the 6-character hex PIN locally (`alpha[0] == codeBytes[0]`) and submits `PairingSecret` to the TV.
    /// If the PIN fails local validation, `PairingError.invalidPin` / `PairingError.malformedPin` is thrown
    /// immediately while keeping the session open so the user can retry.
    public func submitPin(_ hexPin: String) async throws {
        guard case .awaitingPin = state, let conn = transport, let serverKey else {
            throw PairingError.invalidState("Session is not awaiting PIN input.")
        }

        // Local pre-check throws immediately without breaking the active TV PIN dialog.
        let alpha = try PairingSecretCalculator.computeSecret(
            clientKey: identity.rsaPublicKey,
            serverKey: serverKey,
            hexPin: hexPin
        )

        state = .verifyingPin

        do {
            let secretMsg = PairingMessage(
                protocolVersion: 2,
                status: .ok,
                pairingSecret: PairingSecret(secret: alpha)
            )
            try await conn.sendFrame(secretMsg.encode())

            let secretAckMsg = try await readPairingMessage(from: conn)
            if secretAckMsg.status == .badSecret {
                throw PairingError.invalidPin
            }
            try validateStatus(secretAckMsg)
            guard secretAckMsg.pairingSecretAck != nil else {
                throw PairingError.unexpectedMessage("Expected PairingSecretAck.")
            }

            let pairedName = self.serverName
            teardown()
            state = .paired(serverName: pairedName)
        } catch {
            let pairingError = mapError(error)
            teardown()
            state = .failed(pairingError.localizedDescription)
            throw pairingError
        }
    }

    /// Cancels any active pairing session and closes the socket.
    public func cancel() {
        teardown()
        state = .idle
    }

    // MARK: - Helpers

    private func readPairingMessage(from conn: FramedTLSConnection) async throws -> PairingMessage {
        let frame = try await conn.receiveFrame()
        return try PairingMessage(decoding: frame)
    }

    private func validateStatus(_ message: PairingMessage) throws {
        guard message.status == .ok else {
            throw PairingError.serverRejected(message.status)
        }
    }

    private func teardown() {
        transport?.cancel()
        transport = nil
        serverKey = nil
    }

    private func mapError(_ error: Error) -> PairingError {
        if let pairingError = error as? PairingError {
            return pairingError
        }
        return .connectionFailed(error.localizedDescription)
    }
}

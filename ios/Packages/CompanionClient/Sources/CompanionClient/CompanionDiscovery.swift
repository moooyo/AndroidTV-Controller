import Foundation
import Network
import dnssd

/// A Tx5Companion instance discovered on the local network via `_tx5companion._tcp`.
public struct DiscoveredCompanionDevice: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let host: String
    public let port: UInt16
    public let version: String?
    public let deviceModel: String?
    public let authMethod: String?
    public let txtRecord: [String: String]

    public init(
        id: String,
        name: String,
        host: String,
        port: UInt16 = 8766,
        txtRecord: [String: String] = [:]
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.txtRecord = txtRecord
        self.version = txtRecord["version"]
        self.deviceModel = txtRecord["device"]
        self.authMethod = txtRecord["auth"]
    }
}

/// Discovers Tx5Companion services advertising `_tx5companion._tcp` via `NWBrowser`
/// and resolves host, port (default `8766`), and TXT metadata.
@MainActor
@Observable
public final class CompanionDiscovery {
    public static let serviceType = "_tx5companion._tcp"
    public static let defaultPort: UInt16 = 8766

    public private(set) var devices: [DiscoveredCompanionDevice] = []
    public private(set) var isScanning: Bool = false

    private var browser: NWBrowser?
    private var resolveTasks: [String: Task<Void, Never>] = [:]
    private let browserQueue = DispatchQueue(label: "dev.moooyo.companionclient.discovery")

    public init() {}

    public func start() {
        stop()

        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: Self.serviceType,
            domain: nil
        )
        let parameters = NWParameters()
        parameters.includePeerToPeer = false

        let browser = NWBrowser(for: descriptor, using: parameters)
        self.browser = browser

        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    self.isScanning = true
                case .failed, .cancelled:
                    self.isScanning = false
                default:
                    break
                }
            }
        }

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let entries = results.compactMap { result -> (id: String, name: String, type: String, domain: String, txt: [String: String])? in
                guard case .service(let name, let type, let domain, _) = result.endpoint else {
                    return nil
                }
                let txt = Self.parseTXTRecord(result.metadata)
                let id = "\(name).\(type).\(domain)"
                return (id, name, type, domain, txt)
            }

            Task { @MainActor [weak self] in
                self?.reconcile(entries: entries)
            }
        }

        isScanning = true
        browser.start(queue: browserQueue)
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        for task in resolveTasks.values {
            task.cancel()
        }
        resolveTasks.removeAll()
        isScanning = false
    }

    // MARK: - Reconciliation & Resolution

    private func reconcile(entries: [(id: String, name: String, type: String, domain: String, txt: [String: String])]) {
        let activeIDs = Set(entries.map(\.id))

        devices.removeAll { !activeIDs.contains($0.id) }
        for id in Array(resolveTasks.keys) where !activeIDs.contains(id) {
            resolveTasks.removeValue(forKey: id)?.cancel()
        }

        for entry in entries {
            if let index = devices.firstIndex(where: { $0.id == entry.id }) {
                if devices[index].txtRecord != entry.txt {
                    let existing = devices[index]
                    devices[index] = DiscoveredCompanionDevice(
                        id: existing.id,
                        name: existing.name,
                        host: existing.host,
                        port: existing.port,
                        txtRecord: entry.txt
                    )
                }
                continue
            }

            guard resolveTasks[entry.id] == nil else { continue }
            resolveTasks[entry.id] = Task { [weak self] in
                let resolved = await CompanionBonjourResolver.resolve(
                    name: entry.name,
                    type: entry.type,
                    domain: entry.domain,
                    fallbackPort: Self.defaultPort
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    self.resolveTasks.removeValue(forKey: entry.id)
                    guard let resolved else { return }
                    let device = DiscoveredCompanionDevice(
                        id: entry.id,
                        name: entry.name,
                        host: resolved.host,
                        port: resolved.port,
                        txtRecord: entry.txt
                    )
                    if let idx = self.devices.firstIndex(where: { $0.id == device.id }) {
                        self.devices[idx] = device
                    } else {
                        self.devices.append(device)
                        self.devices.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                    }
                }
            }
        }
    }

    private nonisolated static func parseTXTRecord(_ metadata: NWBrowser.Result.Metadata) -> [String: String] {
        guard case .bonjour(let txtRecord) = metadata else { return [:] }
        var dict: [String: String] = [:]
        for key in txtRecord.dictionary.keys {
            if let value = txtRecord.dictionary[key] {
                dict[key] = value
            }
        }
        return dict
    }
}

// MARK: - Pure mDNS Service Resolver

enum CompanionBonjourResolver {
    struct ResolvedEndpoint: Sendable {
        let host: String
        let port: UInt16
    }

    static func resolve(
        name: String,
        type: String,
        domain: String,
        fallbackPort: UInt16,
        timeout: TimeInterval = 4.0
    ) async -> ResolvedEndpoint? {
        guard let srv = await resolveSRV(name: name, type: type, domain: domain, timeout: timeout) else {
            return nil
        }
        let port = srv.port == 0 ? fallbackPort : srv.port
        if let ip = await resolveIPv4(hostTarget: srv.hostTarget, interfaceIndex: srv.interfaceIndex, timeout: timeout) {
            return ResolvedEndpoint(host: ip, port: port)
        }
        let trimmedHost = srv.hostTarget.hasSuffix(".") ? String(srv.hostTarget.dropLast()) : srv.hostTarget
        return ResolvedEndpoint(host: trimmedHost, port: port)
    }

    private struct SRVResult: Sendable {
        let hostTarget: String
        let port: UInt16
        let interfaceIndex: UInt32
    }

    private final class ResolveContext<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T?, Never>?
        var serviceRef: DNSServiceRef?
        var timeoutWork: DispatchWorkItem?
        private var retainedSelf: Unmanaged<ResolveContext<T>>?

        init(_ continuation: CheckedContinuation<T?, Never>) {
            self.continuation = continuation
        }

        func armRetainedPointer() -> UnsafeMutableRawPointer {
            let unmanaged = Unmanaged.passRetained(self)
            retainedSelf = unmanaged
            return unmanaged.toOpaque()
        }

        func finish(_ value: T?) {
            lock.lock()
            let cont = continuation
            continuation = nil
            let ref = serviceRef
            serviceRef = nil
            let work = timeoutWork
            timeoutWork = nil
            let retained = retainedSelf
            retainedSelf = nil
            lock.unlock()

            work?.cancel()
            if let ref {
                DNSServiceRefDeallocate(ref)
            }
            cont?.resume(returning: value)
            retained?.release()
        }
    }

    private static func resolveSRV(
        name: String,
        type: String,
        domain: String,
        timeout: TimeInterval
    ) async -> SRVResult? {
        await withCheckedContinuation { continuation in
            let ctx = ResolveContext<SRVResult>(continuation)
            let rawCtx = ctx.armRetainedPointer()
            let queue = DispatchQueue(label: "dev.moooyo.companionclient.dnssd.srv")

            var ref: DNSServiceRef?
            let err = DNSServiceResolve(
                &ref,
                0,
                0,
                name,
                type,
                domain,
                { _, _, interfaceIndex, errorCode, _, hostTarget, port, _, _, context in
                    guard let context else { return }
                    let ctx = Unmanaged<ResolveContext<SRVResult>>.fromOpaque(context).takeUnretainedValue()
                    if errorCode == kDNSServiceErr_NoError, let hostTarget {
                        let host = String(cString: hostTarget)
                        let hostPort = UInt16(bigEndian: port)
                        ctx.finish(SRVResult(hostTarget: host, port: hostPort, interfaceIndex: interfaceIndex))
                    } else {
                        ctx.finish(nil)
                    }
                },
                rawCtx
            )

            guard err == kDNSServiceErr_NoError, let serviceRef = ref else {
                ctx.finish(nil)
                return
            }

            ctx.serviceRef = serviceRef
            let work = DispatchWorkItem { ctx.finish(nil) }
            ctx.timeoutWork = work
            DNSServiceSetDispatchQueue(serviceRef, queue)
            queue.asyncAfter(deadline: .now() + timeout, execute: work)
        }
    }

    private static func resolveIPv4(
        hostTarget: String,
        interfaceIndex: UInt32,
        timeout: TimeInterval
    ) async -> String? {
        await withCheckedContinuation { continuation in
            let ctx = ResolveContext<String>(continuation)
            let rawCtx = ctx.armRetainedPointer()
            let queue = DispatchQueue(label: "dev.moooyo.companionclient.dnssd.addr")

            var ref: DNSServiceRef?
            let err = DNSServiceGetAddrInfo(
                &ref,
                0,
                interfaceIndex,
                DNSServiceProtocol(kDNSServiceProtocol_IPv4),
                hostTarget,
                { _, _, _, errorCode, _, address, _, context in
                    guard let context else { return }
                    let ctx = Unmanaged<ResolveContext<String>>.fromOpaque(context).takeUnretainedValue()
                    if errorCode == kDNSServiceErr_NoError, let address,
                       address.pointee.sa_family == sa_family_t(AF_INET) {
                        var addr = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                        if inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                            let ip = buf.withUnsafeBufferPointer { ptr -> String in
                                guard let base = ptr.baseAddress else { return "" }
                                return String(cString: base)
                            }
                            if !ip.isEmpty {
                                ctx.finish(ip)
                                return
                            }
                        }
                    }
                    ctx.finish(nil)
                },
                rawCtx
            )

            guard err == kDNSServiceErr_NoError, let serviceRef = ref else {
                ctx.finish(nil)
                return
            }

            ctx.serviceRef = serviceRef
            let work = DispatchWorkItem { ctx.finish(nil) }
            ctx.timeoutWork = work
            DNSServiceSetDispatchQueue(serviceRef, queue)
            queue.asyncAfter(deadline: .now() + timeout, execute: work)
        }
    }
}

import Foundation
import Network
import Security

private enum RemoteTLS {
    // The external-PSK path on Apple platforms uses TLS 1.2. Require ECDHE and AEAD,
    // and check the result because Network.framework may offer extra suites.
    static let suite = UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256)

    static func parameters(key: Data, link: RemoteLink, port: NWEndpoint.Port = .any) throws -> NWParameters {
        guard link.canBind, key.count == 32, let cipher = tls_ciphersuite_t(rawValue: suite) else {
            throw RemoteError.connection
        }
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_append_tls_ciphersuite(options, cipher)
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        sec_protocol_options_set_tls_renegotiation_enabled(options, false)
        sec_protocol_options_set_tls_false_start_enabled(options, false)
        let psk = key.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("concertino-remote-v1".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, psk as __DispatchData, identity as __DispatchData)
        let parameters = NWParameters(tls: tls)
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(link.local), port: port)
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        parameters.acceptLocalOnly = !link.virtual
        parameters.preferNoProxies = true
        parameters.includePeerToPeer = false
        if link.local == .loopback {
            // The byte relay terminates locally. TLS still runs between paired apps.
            guard link == .loopback else { throw RemoteError.connection }
            parameters.requiredInterfaceType = .loopback
        } else if link.virtual {
            parameters.prohibitedInterfaceTypes = [.loopback, .cellular]
        } else {
            parameters.prohibitedInterfaceTypes = [.loopback, .cellular, .other]
            #if os(iOS)
            parameters.requiredInterfaceType = .wifi
            #endif
        }
        return parameters
    }

    static func comparisonCode(_ connection: NWConnection) -> String? {
        guard let tls = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else {
            return nil
        }
        let metadata = tls.securityProtocolMetadata
        let label = "EXPORTER-concertino-remote-comparison-v1"
        guard sec_protocol_metadata_get_negotiated_tls_protocol_version(metadata) == .TLSv12,
              sec_protocol_metadata_get_negotiated_tls_ciphersuite(metadata).rawValue == suite,
              !sec_protocol_metadata_get_early_data_accepted(metadata),
              let bytes = sec_protocol_metadata_create_secret(metadata, label.utf8.count, label, 4) else {
            return nil
        }
        // A short human comparison of this exact TLS channel. Never a password or a key.
        let exported = Data(bytes as DispatchData)
        guard exported.count == 4 else { return nil }
        let value = exported.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return String(format: "%06u", value % 1_000_000)
    }
}

/// A single in-flight operation per direction. Closing the transport fails all
/// waiters, including a read whose peer stopped halfway through a frame.
@MainActor private final class RemoteWait<Value: Sendable> {
    private var pending: CheckedContinuation<Value, Error>?
    private var timer: Task<Void, Never>?
    private var deadline: ContinuousClock.Instant?

    func run(timeout: TimeInterval, close: @escaping @MainActor @Sendable () -> Void,
             start: () -> Void) async throws -> Value {
        guard pending == nil, timeout.isFinite, timeout > 0, timeout <= 120, !Task.isCancelled else {
            close()
            throw RemoteError.connection
        }
        let end = ContinuousClock.now.advanced(by: .seconds(timeout))
        let value: Value = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                deadline = end
                timer = Task { [weak self] in
                    do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
                    if self?.deadline == end { close() }
                }
                start()
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                if self?.deadline == end { close() }
            }
        }
        guard !Task.isCancelled, .now < end else {
            close()
            throw RemoteError.connection
        }
        return value
    }

    func finish(_ result: Result<Value, Error> = .failure(RemoteError.connection)) {
        guard let pending else { return }
        self.pending = nil
        deadline = nil
        timer?.cancel()
        timer = nil
        pending.resume(with: result)
    }
}

@MainActor final class RemoteChannel {
    nonisolated static let limit = 512 * 1024
    var onClose: (() -> Void)?

    private let connection: NWConnection
    private let link: RemoteLink
    private enum State { case idle, connecting, ready, closed }
    private var state = State.idle
    private let opening = RemoteWait<String>()
    private let reading = RemoteWait<Data>()
    private let writing = RemoteWait<Void>()

    init(to endpoint: NWEndpoint, key: Data, link: RemoteLink) throws {
        switch endpoint {
        case .hostPort(.ipv4(let ip), let port) where port != .any && link.includes(ip):
            break
        case .service(let name, let type, let domain, _) where !link.virtual && link.local != .loopback &&
            !name.isEmpty && ["_concertino._tcp", "_concertino._tcp."].contains(type) &&
            ["local", "local."].contains(domain):
            break
        default: throw RemoteError.connection
        }
        self.link = link
        connection = NWConnection(to: endpoint, using: try RemoteTLS.parameters(key: key, link: link))
    }

    fileprivate init(incoming: NWConnection, link: RemoteLink) {
        self.link = link
        connection = incoming
    }

    deinit { connection.cancel() }

    // A Bonjour service name is never sufficient proof of a permitted route.
    private func permitted(_ path: NWPath?) -> Bool {
        guard let path, path.status == .satisfied,
              case .hostPort(.ipv4(let local), _) = path.localEndpoint,
              case .hostPort(.ipv4(let remote), let remotePort) = path.remoteEndpoint,
              local.rawValue == link.local.rawValue, link.includes(remote) else { return false }
        if case .hostPort(.ipv4(let expected), let port) = connection.endpoint {
            return expected.rawValue == remote.rawValue && port == remotePort
        }
        return !link.virtual && link.local != .loopback
    }

    func open() async throws -> String {
        guard state == .idle else { close(); throw RemoteError.connection }
        state = .connecting
        return try await opening.run(timeout: 8, close: { self.close() }) {
            connection.stateUpdateHandler = { [weak self] event in
                MainActor.assumeIsolated { self?.changed(event) }
            }
            connection.pathUpdateHandler = { [weak self] path in
                MainActor.assumeIsolated {
                    guard let self, self.state == .ready else { return }
                    if !self.permitted(path) { self.close() }
                }
            }
            connection.start(queue: .main)
        }
    }

    private func changed(_ event: NWConnection.State) {
        guard state != .closed else { return }
        switch event {
        case .ready:
            guard state == .connecting, permitted(connection.currentPath),
                  let code = RemoteTLS.comparisonCode(connection) else { return close() }
            state = .ready
            opening.finish(.success(code))
        case .cancelled, .failed, .waiting(.tls), .waiting(.posix(.ECONNREFUSED)): close()
        case .waiting where state == .ready: close()
        default: break
        }
    }

    func send(_ data: Data) async throws {
        guard state == .ready, data.count <= Self.limit else { close(); throw RemoteError.connection }
        var size = UInt32(data.count).bigEndian
        var frame = Data(bytes: &size, count: MemoryLayout<UInt32>.size)
        frame.append(data)
        try await writing.run(timeout: 45, close: { self.close() }) {
            connection.send(content: frame, completion: .contentProcessed { [weak self] error in
                MainActor.assumeIsolated {
                    guard let self, self.state == .ready else { return }
                    if error != nil { return self.close() }
                    self.writing.finish(.success(()))
                }
            })
        }
    }

    func read(timeout: TimeInterval = 45) async throws -> Data {
        guard state == .ready else { close(); throw RemoteError.connection }
        return try await reading.run(timeout: timeout, close: { self.close() }) {
            receive(count: 4, header: true)
        }
    }

    private func receive(count: Int, header: Bool) {
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] data, _, _, error in
            MainActor.assumeIsolated {
                guard let self, self.state == .ready else { return }
                guard error == nil, let data, data.count == count else { return self.close() }
                guard header else { return self.reading.finish(.success(data)) }
                let size = data.reduce(0) { ($0 << 8) | Int($1) }
                guard size <= Self.limit else { return self.close() }
                guard size > 0 else { return self.reading.finish(.success(Data())) }
                self.receive(count: size, header: false)
            }
        }
    }

    func close() {
        guard state != .closed else { return }
        state = .closed
        connection.cancel()
        opening.finish()
        reading.finish()
        writing.finish()
        let callback = onClose
        onClose = nil
        callback?()
    }
}

@MainActor final class RemoteListener {
    var onAccept: ((RemoteChannel) -> Void)?
    var onClose: (() -> Void)?

    private let listener: NWListener
    private let link: RemoteLink
    private let port: UInt16
    private let opening = RemoteWait<UInt16>()
    private enum State { case idle, starting, ready, closed }
    private var state = State.idle

    init(link: RemoteLink, port: UInt16, key: Data, service: String?) throws {
        guard let localPort = NWEndpoint.Port(rawValue: port) else { throw RemoteError.connection }
        self.link = link
        self.port = port
        let parameters = try RemoteTLS.parameters(key: key, link: link, port: localPort)
        // Include the first ephemeral bind. It becomes the device's fixed
        // endpoint and may still have closing connections on a fast restart.
        parameters.allowLocalEndpointReuse = true
        do { listener = try NWListener(using: parameters) } catch { throw RemoteError.connection }
        if let service, !link.virtual, link.local != .loopback {
            guard !service.isEmpty, service.utf8.count <= 63 else { throw RemoteError.connection }
            listener.service = .init(name: service, type: "_concertino._tcp", domain: "local.")
        }
    }

    deinit { listener.cancel() }

    func open() async throws -> UInt16 {
        guard state == .idle else { close(); throw RemoteError.connection }
        state = .starting
        return try await opening.run(timeout: 8, close: { self.close() }) {
            listener.stateUpdateHandler = { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, self.state != .closed else { return }
                    switch event {
                    case .ready:
                        guard let value = self.listener.port?.rawValue, value > 0,
                              self.port == 0 || self.port == value else { return self.close() }
                        self.state = .ready
                        self.opening.finish(.success(value))
                    case .cancelled, .failed: self.close()
                    case .waiting where self.state == .ready: self.close()
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] peer in
                MainActor.assumeIsolated {
                    guard let self, self.state == .ready, let accept = self.onAccept,
                          case .hostPort(.ipv4(let address), _) = peer.endpoint,
                          self.link.includes(address) else { return peer.cancel() }
                    accept(RemoteChannel(incoming: peer, link: self.link))
                }
            }
            listener.start(queue: .main)
        }
    }

    func close() {
        guard state != .closed else { return }
        state = .closed
        listener.cancel()
        opening.finish()
        onAccept = nil
        let callback = onClose
        onClose = nil
        callback?()
    }
}

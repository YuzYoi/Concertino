import CryptoKit
import Foundation
import Network
import Security

/// The relay carries the paired apps' existing TLS stream. The outer WSS
/// connection authenticates the relay, never the device on the other end.
@MainActor final class RemoteRelay {
    private nonisolated static let limit = 64 * 1024
    private let peer: RemotePeer
    private let url: URL?
    private var hosting = false
    private var ready: (@MainActor (UInt16?) -> Void)?
    private var wire: NWConnection?
    private var listener: NWListener?
    private var local: NWConnection?
    private var timer: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var delay = 1

    init(peer: RemotePeer) {
        self.peer = peer
        url = peer.secret.count == 32 && peer.port > 0 ? peer.alternate.flatMap(Self.endpoint) : nil
    }

    deinit {
        timer?.cancel()
        retry?.cancel()
        wire?.cancel()
        listener?.cancel()
        local?.cancel()
        if let ready { Task { @MainActor in ready(nil) } }
    }

    nonisolated static func valid(_ text: String) -> Bool { endpoint(text) != nil }

    // Parse the literal authority first. Never let URL normalization turn
    // escaped delimiters, credentials or a relative path into another host.
    private nonisolated static func endpoint(_ text: String) -> URL? {
        guard text.utf8.count <= 271, text.hasPrefix("wss://") else { return nil }
        var authority = text.dropFirst(6)
        if authority.hasSuffix("/relay") { authority = authority.dropLast(6) }
        let parts = authority.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else { return nil }
        if parts.count == 2 {
            guard let port = UInt16(parts[1]), port > 0, String(port) == parts[1] else { return nil }
        }
        let host = parts[0]
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.count <= 253, labels.count >= 2, let last = labels.last,
              last.first?.isLetter == true,
              labels.allSatisfy({ label in
                  (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                      label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }) else { return nil }
        return URL(string: "wss://\(authority)/relay", encodingInvalidCharacters: false)
    }

    private nonisolated static func token(_ peer: RemotePeer) -> String {
        let purpose = Data("io.github.idealstarry.concertino/relay/v1".utf8)
        return HMAC<SHA256>.authenticationCode(for: purpose, using: SymmetricKey(data: peer.secret))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Only this digest goes in the administrator's allowlist.
    nonisolated static func registration(for peer: RemotePeer) -> String {
        guard peer.secret.count == 32 else { return "" }
        return SHA256.hash(data: Data(token(peer).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func serve() {
        guard !hosting, wire == nil, let url else { return }
        hosting = true
        open(url)
    }

    func connect(_ ready: @escaping @MainActor (UInt16?) -> Void) {
        guard !hosting, wire == nil, let url else { ready(nil); return }
        self.ready = ready
        open(url)
    }

    func stop() {
        hosting = false
        retry?.cancel()
        retry = nil
        delay = 1
        close()
    }

    private func close() {
        timer?.cancel()
        timer = nil
        let callback = ready
        ready = nil
        // Invalidate all identities before cancellation schedules callbacks.
        let old = (wire: wire, listener: listener, local: local)
        wire = nil
        listener = nil
        local = nil
        old.wire?.cancel()
        old.listener?.cancel()
        old.local?.cancel()
        if hosting, let url {
            let seconds = delay
            delay = min(delay * 2, 30)
            retry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                guard !Task.isCancelled, let self, self.hosting, self.wire == nil else { return }
                self.retry = nil
                self.open(url)
            }
        }
        callback?(nil)
    }

    private func expire(after seconds: Int) {
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }

    private func open(_ url: URL) {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 45
        tcp.keepaliveInterval = 10
        tcp.keepaliveCount = 3
        let parameters = NWParameters(tls: tls, tcp: tcp)
        let ws = NWProtocolWebSocket.Options(.version13)
        ws.maximumMessageSize = Self.limit
        ws.autoReplyPing = true
        ws.setAdditionalHeaders([
            ("Authorization", "Bearer " + Self.token(peer)),
            ("X-Concertino-Role", hosting ? "host" : "client")
        ])
        // One HTTP/1.1 upgrade on one TLS connection. There is no URL loader
        // or redirect handler that can replay the credential at another URL.
        parameters.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        let connection = NWConnection(to: .url(url), using: parameters)
        wire = connection
        expire(after: 12)
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            MainActor.assumeIsolated {
                guard let self, let connection, self.wire === connection else { return }
                switch state {
                case .ready:
                    // A registered host may wait indefinitely for the phone.
                    if self.hosting { self.timer?.cancel(); self.timer = nil }
                    self.receive(connection, opening: true)
                case .failed, .waiting, .cancelled: self.close()
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }

    private static func loopback() -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        parameters.requiredInterfaceType = .loopback
        parameters.acceptLocalOnly = true
        parameters.preferNoProxies = true
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        return parameters
    }

    private func paired() {
        if hosting {
            expire(after: 8)
            guard let port = NWEndpoint.Port(rawValue: peer.port) else { return close() }
            startLocal(NWConnection(host: .ipv4(.loopback), port: port, using: Self.loopback()))
            return
        }
        guard let listener = try? NWListener(using: Self.loopback()) else { return close() }
        listener.newConnectionLimit = 1
        self.listener = listener
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            MainActor.assumeIsolated {
                guard let self, let listener, self.listener === listener else { return }
                switch state {
                case .ready:
                    guard let port = listener.port?.rawValue, port >= 1024, let callback = self.ready else { return self.close() }
                    self.ready = nil
                    self.expire(after: 8)
                    callback(port)
                case .failed, .waiting, .cancelled: self.close()
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self, weak listener] connection in
            MainActor.assumeIsolated {
                guard let self, let listener, self.listener === listener, self.ready == nil,
                      case .hostPort(.ipv4(let address), _) = connection.endpoint,
                      address.rawValue == IPv4Address.loopback.rawValue else { return connection.cancel() }
                self.listener = nil
                listener.cancel()
                self.startLocal(connection)
            }
        }
        listener.start(queue: .main)
    }

    private func startLocal(_ connection: NWConnection) {
        local = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            MainActor.assumeIsolated {
                guard let self, let connection, self.local === connection else { return }
                switch state {
                case .ready:
                    guard let path = connection.currentPath, path.status == .satisfied,
                          case .hostPort(.ipv4(let local), _) = path.localEndpoint,
                          case .hostPort(.ipv4(let remote), let port) = path.remoteEndpoint,
                          local.rawValue == IPv4Address.loopback.rawValue,
                          remote.rawValue == IPv4Address.loopback.rawValue,
                          !self.hosting || port.rawValue == self.peer.port,
                          let wire = self.wire else { return self.close() }
                    self.timer?.cancel()
                    self.timer = nil
                    self.delay = 1
                    self.receive(wire, opening: false)
                    self.read(connection)
                case .failed, .waiting, .cancelled: self.close()
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }

    // Each direction has a single outstanding read or write. Start the next
    // read only when the opposite transport has processed the entire buffer.
    private func receive(_ connection: NWConnection, opening: Bool) {
        connection.receiveMessage { [weak self, weak connection] data, context, complete, error in
            MainActor.assumeIsolated {
                guard let self, let connection, self.wire === connection else { return }
                guard error == nil, complete,
                      let frame = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                        as? NWProtocolWebSocket.Metadata else { return self.close() }
                if frame.opcode == .ping || frame.opcode == .pong { return self.receive(connection, opening: opening) }
                if opening {
                    guard frame.opcode == .text, data == Data("ready".utf8) else { return self.close() }
                    return self.paired()
                }
                guard frame.opcode == .binary, let data, (1...Self.limit).contains(data.count),
                      let local = self.local else { return self.close() }
                local.send(content: data, completion: .contentProcessed { [weak self, weak connection] error in
                    MainActor.assumeIsolated {
                        guard let self, let connection, self.wire === connection else { return }
                        if error != nil { self.close() } else { self.receive(connection, opening: false) }
                    }
                })
            }
        }
    }

    private func read(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.limit) { [weak self, weak connection] data, _, end, error in
            MainActor.assumeIsolated {
                guard let self, let connection, self.local === connection else { return }
                guard error == nil, let data, !data.isEmpty, let wire = self.wire else { return self.close() }
                let frame = NWProtocolWebSocket.Metadata(opcode: .binary)
                let context = NWConnection.ContentContext(identifier: "relay", metadata: [frame])
                // Local send completion does not imply the relay has drained its
                // queue. Stay below its 2 MiB/s and 256 messages/s per sender.
                let next = DispatchTime.now() + .milliseconds(max(5, (data.count + 2047) / 2048))
                wire.send(content: data, contentContext: context, isComplete: true,
                          completion: .contentProcessed { [weak self, weak connection] error in
                    MainActor.assumeIsolated {
                        guard let self, let connection, self.local === connection else { return }
                        guard error == nil, !end else { return self.close() }
                        DispatchQueue.main.asyncAfter(deadline: next) { [weak self, weak connection] in
                            guard let self, let connection, self.local === connection else { return }
                            self.read(connection)
                        }
                    }
                })
            }
        }
    }
}

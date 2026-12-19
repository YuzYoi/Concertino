import Foundation

/// A launch-only hint, never a saved preference. It cannot change system
/// settings or select a proxy. It only permits starting our original local
/// listener during a transfer to this user's verified temporary worker.
struct UpdateRelay: Sendable {
    static let key = "CONCERTINO_UPDATE_RELAY"
    let port: Int
    let owner: pid_t
    let receiptHash: String

    init(port: Int, owner: pid_t, receipt: Data) {
        self.port = port
        self.owner = owner
        receiptHash = MihomoFiles.digest(receipt)
    }

    var argument: String { "\(port):\(owner):\(receiptHash)" }

    static func fromLaunch() -> Self? {
        guard let argument = ProcessInfo.processInfo.environment[key] else { return nil }
        unsetenv(key)
        guard let bytes = try? Data(contentsOf: MihomoFiles.shared.receipt) else { return nil }
        return decode(argument, receipt: bytes)
    }

    static func decode(_ argument: String, receipt: Data) -> Self? {
        let fields = argument.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 3, let port = Int(fields[0]), (1024...65535).contains(port),
              let owner = pid_t(fields[1]), owner > 1 else { return nil }
        let value = Self(port: port, owner: owner, receipt: receipt)
        return value.argument == argument ? value : nil
    }

    func matches(_ settings: [String: Any], record: SystemProxy.Receipt,
                 listener: (Int) -> pid_t? = ProxyBackground.listenerOwner) -> Bool {
        port != record.port && (1024...65535).contains(port) && owner > 1 &&
            SystemProxy.matches(settings, port: port) && listener(port) == owner
    }

    /// The updater owns the receipt during a verified transfer. This also
    /// keeps older apps from entering Authorization Services on normal quit.
    /// Retain a second copy in the relay directory until the handoff ends.
    func holdReceipt(_ url: URL, backup: URL, live: [String: Any], local: LocalProxyHandoff,
                     listener: (Int) -> pid_t? = ProxyBackground.listenerOwner) throws {
        let bytes = try Data(contentsOf: backup)
        let record = try PropertyListDecoder().decode(SystemProxy.Receipt.self, from: bytes)
        guard MihomoFiles.digest(bytes) == receiptHash, matches(live, record: record, listener: listener),
              local.hasMoved(from: record, live: live), try Data(contentsOf: url) == bytes
        else { throw ProxyFailure.changed }
        guard unlink(url.path) == 0 else { throw ProxyFailure.save }
    }

    func restoreReceipt(_ url: URL, backup: URL) throws {
        let bytes = try Data(contentsOf: backup)
        guard MihomoFiles.digest(bytes) == receiptHash else { throw ProxyFailure.changed }
        if link(backup.path, url.path) < 0 && errno != EEXIST { throw ProxyFailure.save }
        guard try Data(contentsOf: url) == bytes else { throw ProxyFailure.changed }
    }

    /// A timed-out networksetup process can leave a pending macOS request
    /// behind. Never replay it, even when recovery re-enters the same path.
    final class Handback {
        private(set) var attempted = false
        private(set) var quitting: pid_t?

        func requestedQuit(of owner: pid_t) { quitting = owner }

        func run(owner: pid_t, _ write: () throws -> Void) throws {
            guard owner > 1, owner != quitting, !attempted else { throw ProxyFailure.restore }
            attempted = true
            try write()
        }
    }
}

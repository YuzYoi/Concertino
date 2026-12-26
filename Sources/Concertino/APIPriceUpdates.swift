import ConcertinoCore
import Foundation
import Observation

/// Only the signed public document travels over the network. The request is
/// identical for every installation, regardless of clients, plans or usage.
actor APIPriceStore {
    enum Result: Equatable { case current, updated, unavailable, rejected, saveFailed }
    static let url = URL(string: "https://raw.githubusercontent.com/\(ReleaseCheck.repository)/main/docs/api-prices.json")!
    private let file: URL?
    private let publicKey: String?
    private var loaded: APIPriceCatalog?

    init(file: URL?, publicKey: String? = Bundle.main.object(forInfoDictionaryKey: "ConcertinoUpdatePublicKey") as? String) {
        self.file = file
        self.publicKey = publicKey
    }

    private func cached() -> APIPriceCatalog? {
        guard let file, let publicKey else { return nil }
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (1...Int64(APIPriceCatalog.limit)).contains(info.st_size),
              let data = try? handle.read(upToCount: APIPriceCatalog.limit + 1),
              data.count == info.st_size else { return nil }
        return APIPriceCatalog(signed: data, publicKey: publicKey)
    }

    func snapshot() -> APIPriceCatalog {
        if let loaded { return loaded }
        let seed = APIPriceCatalog.bundled
        let local = cached()
        let result = local.flatMap { $0.supersedes(seed) ? $0 : nil } ?? seed
        loaded = result
        return result
    }

    static func download(fetch: AppUpdate.Fetch) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await fetch(request)
        guard response.url == url, response.statusCode == 200, data.count <= APIPriceCatalog.limit
        else { throw URLError(.badServerResponse) }
        return data
    }

    func refresh(fetch: (@Sendable () async throws -> Data)? = nil) async -> Result {
        guard let publicKey, let file, !Task.isCancelled else { return .unavailable }
        let data: Data
        do {
            if let fetch { data = try await fetch() }
            else {
                data = try await AppUpdate.withClient(limit: APIPriceCatalog.limit) { try await Self.download(fetch: $0) }
            }
        } catch { return .unavailable }
        guard !Task.isCancelled else { return .unavailable }
        guard let candidate = APIPriceCatalog(signed: data, publicKey: publicKey) else { return .rejected }
        // Compare after the suspension, against the latest successful install.
        let current = snapshot()
        if candidate.edition == current.edition { return .current }
        guard candidate.supersedes(current) else { return .rejected }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Task.checkCancellation()
            try data.write(to: file, options: .atomic)
            loaded = candidate
            return .updated
        } catch { return .saveFailed }
    }
}

/// Background checks share the existing daily preference, but have independent
/// timestamps and never involve the app installer. A manual check can join one.
@MainActor @Observable final class APIPriceUpdates {
    private static let lastAttempt = "lastAPIPriceCheck.v1"
    let store: APIPriceStore
    private let defaults: UserDefaults
    private let fetch: (@Sendable () async throws -> Data)?
    private var pending: Task<Void, Never>?
    private var manual = false
    private var stopped = false
    private(set) var generation = 0
    private(set) var result: APIPriceStore.Result?
    var checking: Bool { pending != nil }

    init(defaults: UserDefaults, store: APIPriceStore, fetch: (@Sendable () async throws -> Data)? = nil) {
        self.defaults = defaults
        self.store = store
        self.fetch = fetch
    }

    @discardableResult
    func check(automatic: Bool, now: Date = Date(), onChange: @escaping @MainActor () -> Void) -> Task<Void, Never>? {
        guard !stopped else { return nil }
        if let pending {
            if !automatic { manual = true }
            return pending
        }
        if automatic, let last = defaults.object(forKey: Self.lastAttempt) as? Date,
           now.timeIntervalSince(last) < 86_400 {
            if last > now { defaults.set(now, forKey: Self.lastAttempt) }
            return nil
        }
        defaults.set(now, forKey: Self.lastAttempt)
        manual = !automatic
        result = nil
        let task = Task(priority: .utility) { [weak self, store, fetch] in
            let outcome = await store.refresh(fetch: fetch)
            guard let self else { return }
            self.pending = nil
            guard !self.stopped else { return }
            if self.manual && !Task.isCancelled { self.result = outcome }
            if outcome == .updated {
                self.generation &+= 1
                onChange()
            }
        }
        pending = task
        return task
    }

    func cancelAutomatic() {
        if !manual { pending?.cancel() }
    }

    func stop() {
        stopped = true
        pending?.cancel()
    }
}

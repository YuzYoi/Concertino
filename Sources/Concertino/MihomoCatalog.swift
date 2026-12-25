import Darwin
import Foundation

/// The download target is frozen before confirmation. GitHub's latest tag is
/// informational and can neither change this target nor supply an arbitrary URL.
struct MihomoRelease: Equatable, Sendable {
    let version: String
    let archive: String
    let executable: String
    let size: Int?
    let proof: Data?

    private init() {
        version = VerifiedMihomo.version
        archive = VerifiedMihomo.archiveDigest
        executable = VerifiedMihomo.official
        size = nil
        proof = nil
    }

    init?(_ data: Data) {
        guard let manifest = MihomoManifest(data) else { return nil }
        version = manifest.version
        archive = manifest.asset.archive
        executable = manifest.asset.executable
        size = manifest.asset.size
        proof = data
    }

    static let legacy = MihomoRelease()
    static let bundled: Self = {
        guard let url = Bundle.main.url(forResource: "mihomo", withExtension: "json"),
              let data = try? Data(contentsOf: url), let seed = Self(data),
              seed.newer(than: legacy.version) else { return legacy }
        return seed
    }()

    func newer(than other: String) -> Bool {
        guard let current = ReleaseCheck.components(other), let next = ReleaseCheck.components(version)
        else { return false }
        return current.lexicographicallyPrecedes(next)
    }

    var url: URL {
        let file = "mihomo-darwin-\(VerifiedMihomo.architecture)-\(version).gz"
        return URL(string: "https://github.com/MetaCubeX/mihomo/releases/download/\(version)/\(file)")!
    }
}

struct MihomoCatalog: Sendable {
    let target: MihomoRelease
    let upstream: ReleaseCheck
    static let url = URL(string: "https://raw.githubusercontent.com/\(ReleaseCheck.repository)/main/docs/mihomo.json")!

    static func check() async -> Self {
        async let upstream = ReleaseCheck.checkMihomo()
        let result = await fetch()
        return await resolve(result, upstream: upstream)
    }

    // A packaged, signed snapshot works before the first catalog is published.
    // An invalid response must never turn an unverified version into an offer.
    static func resolve(_ data: Data?, upstream: ReleaseCheck,
                        seed: MihomoRelease = .bundled) -> Self {
        var target = seed
        if let data {
            guard let release = MihomoRelease(data) else { return Self(target: seed, upstream: .failed) }
            if release.newer(than: seed.version) { target = release }
            // A valid catalog is sufficient even when GitHub's separate
            // latest-tag API is rate limited or temporarily unavailable.
            if upstream == .rateLimited || upstream == .failed || upstream == .noPublicRelease {
                return Self(target: target, upstream: .current)
            }
        }
        if case .available(let tag) = upstream,
           let latest = ReleaseCheck.components(tag), let supported = ReleaseCheck.components(target.version),
           !supported.lexicographicallyPrecedes(latest) {
            return Self(target: target, upstream: .current)
        }
        return Self(target: target, upstream: upstream)
    }

    private static func fetch() async -> Data? {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 12
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            let (stream, response) = try await session.bytes(from: url)
            guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            guard response.expectedContentLength <= MihomoManifest.limit else { return Data() }
            var bytes = Data()
            for try await byte in stream {
                guard bytes.count < MihomoManifest.limit else { return Data() }
                bytes.append(byte)
            }
            return bytes
        } catch { return nil }
    }
}

extension MihomoFiles {
    struct Installed: Sendable {
        let fingerprint: String
        let version: String
        let proof: Data?
    }

    // Index proofs by executable digest, so the running and rollback copies
    // remain verifiable independently, including across a crash or offline.
    private static func proofURL(_ root: URL, _ digest: String) -> URL {
        root.appendingPathComponent("mihomo-\(digest).json")
    }

    static func installed(_ file: URL) -> Installed? {
        var info = stat()
        guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (1..<100_000_000).contains(info.st_size),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        let hash = digest(data)
        if let pinned = VerifiedMihomo.builds[hash] {
            return Installed(fingerprint: hash, version: pinned, proof: nil)
        }
        let proof = proofURL(file.deletingLastPathComponent(), hash)
        let fd = open(proof.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (1...Int64(MihomoManifest.limit)).contains(info.st_size),
              let bytes = try? handle.read(upToCount: MihomoManifest.limit + 1),
              bytes.count == info.st_size, let manifest = MihomoManifest(bytes),
              manifest.asset.executable == hash else { return nil }
        return Installed(fingerprint: hash, version: manifest.version, proof: bytes)
    }

    func saveProof(_ data: Data?, for digest: String) throws {
        guard let data else {
            guard VerifiedMihomo.builds[digest] != nil else { throw ProxyFailure.binary }
            return
        }
        guard MihomoManifest(data)?.asset.executable == digest else { throw ProxyFailure.binary }
        try write(data, to: Self.proofURL(root, digest))
    }
}

import Foundation
import Darwin
import ConcertinoCore

extension MihomoFiles {
    var previous: URL { root.appendingPathComponent("mihomo.previous") }
    var pending: URL { root.appendingPathComponent("mihomo.rollback") }

    /// Serialize recovery and replacement even if a second copy of Concertino opens.
    func reserveUpdate() throws -> Int32 {
        try prepare()
        let fd = open(root.appendingPathComponent("update.lock").path,
                      O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw ProxyFailure.save }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); throw ProxyFailure.changed }
        return fd
    }

    /// Keep only local, compiled-in hashes in the TUN trust boundary. Never
    /// read an executable path, version or digest from a profile or receipt.
    func restoreExecutable(from backup: URL) throws {
        guard Self.trusted(backup), let data = try? Data(contentsOf: backup),
              Self.builds[Self.digest(data)] != nil else { throw ProxyFailure.binary }
        try write(data, to: binary, mode: 0o700)
    }

    /// The old inode stays executable even if the app exits between the
    /// atomic rename and successful verification. Use it on the next launch.
    func recoverPendingUpdate() throws {
        guard FileManager.default.fileExists(atPath: pending.path) else { return }
        guard Self.trusted(pending) else { throw ProxyFailure.binary }
        var old = stat(), active = stat()
        if lstat(pending.path, &old) == 0, lstat(binary.path, &active) == 0,
           old.st_dev == active.st_dev, old.st_ino == active.st_ino {
            guard unlink(pending.path) == 0 else { throw ProxyFailure.save }
        } else {
            guard rename(pending.path, binary.path) == 0 else { throw ProxyFailure.save }
        }
    }

    func beginUpdate(_ candidate: MihomoFiles, replacing hash: String) throws {
        try prepare()
        try candidate.prepare()
        guard MihomoUpdate.resolve(fingerprint: hash) == .upgrade,
              candidate.root.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path,
              Self.fingerprint(binary) == hash, Self.fingerprint(candidate.binary) == Self.official,
              access(candidate.binary.path, X_OK) == 0 else { throw ProxyFailure.binary }
        guard link(binary.path, pending.path) == 0 else { throw ProxyFailure.save }
        guard rename(candidate.binary.path, binary.path) == 0 else {
            unlink(pending.path)
            throw ProxyFailure.save
        }
    }

    func finishUpdate() throws {
        guard Self.fingerprint(binary) == Self.official, Self.trusted(pending),
              rename(pending.path, previous.path) == 0 else { throw ProxyFailure.save }
    }

    /// This checks all saved profiles without touching the current socket,
    /// cache, proxy lease, preferences or the user's listening ports.
    func preflight(_ library: ProxyLibrary, extraPort: Int?) async throws {
        guard Self.fingerprint(binary) == Self.official else { throw ProxyFailure.binary }
        let runtime = MihomoRuntime(files: self)
        for profile in library.profiles {
            try Task.checkCancellation()
            _ = try await runtime.check(profile, port: library.port, extraPort: extraPort)
        }
        guard let trialPort = (37100...37200).first(where: {
            $0 != library.port && $0 != extraPort && MihomoRuntime.portFree($0)
        }) else { throw ProxyFailure.port }
        var isolated = library
        isolated.additionalPort = nil
        isolated.resumeService = nil
        isolated.port = trialPort
        do {
            try await runtime.apply(isolated, previous: isolated, persist: false)
            guard await Self.reachable(port: trialPort) else { throw ProxyFailure.connectivity }
        } catch {
            await runtime.stop()
            throw error
        }
        await runtime.stop()
    }

    /// Require a real TLS response through each protocol. Neither curl's
    /// config nor the process's proxy/no-proxy environment may bypass the test.
    static func reachable(port: Int) async -> Bool {
        guard (1024...65535).contains(port) else { return false }
        @Sendable func test(_ scheme: String) async -> Bool {
            for site in ["https://cp.cloudflare.com/generate_204", "https://www.gstatic.com/generate_204"] {
                guard !Task.isCancelled else { return false }
                let args = ["--disable", "--silent", "--noproxy", "", "--proxy", "\(scheme)://127.0.0.1:\(port)",
                            "--max-time", "5", "-o", "/dev/null", "--write-out", "%{http_code}", site]
                if let (code, response) = await VPSDiagnostics.run("/usr/bin/curl", args, timeout: 6),
                   code == 0, response.trimmingCharacters(in: .whitespacesAndNewlines) == "204" { return true }
            }
            return false
        }
        async let web = test("http")
        async let socks = test("socks5h")
        let success = await (web, socks)
        return success.0 && success.1
    }
}

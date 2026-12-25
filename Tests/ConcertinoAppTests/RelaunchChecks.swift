import Foundation
import Darwin
import Security
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

/// Synthetic packages exercise the real same-volume directory exchange. The
/// inspection and launch callbacks never open an app or consult live settings.
@MainActor enum RelaunchChecks {
    private typealias Worker = RelaunchConcertino
    private typealias Package = Worker.Package

    static func run(in folder: URL) async throws {
        try requestChecks()
        try await connectionChecks()
        try signatureChecks()
        try stagingChecks(in: folder.appendingPathComponent("staging"))
        try idleChecks(in: MihomoFiles(root: folder.appendingPathComponent("unused")))
        for outcome in Outcome.allCases {
            try await transaction(outcome, in: folder.appendingPathComponent(outcome.rawValue))
        }
    }

    // This is a real loopback TCP stream. No network preferences or installed
    // listener are touched, even when this runs in a release build.
    private static func connectionChecks() async throws {
        typealias Connections = UpdateConnections
        let server = socket(AF_INET, SOCK_STREAM, 0)
        guard server >= 0 else { throw AppCheckFailure("Missing test listener") }
        defer { close(server) }
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(length)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let port = try withUnsafeMutablePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                guard bind(server, $0, length) == 0, listen(server, 1) == 0,
                      getsockname(server, $0, &length) == 0 else { throw AppCheckFailure("Cannot bind loopback") }
            }
            return Int(UInt16(bigEndian: pointer.pointee.sin_port))
        }
        try await Connections.check([port], allowReconnect: false, attempts: 2, pause: {})
        do {
            let client = socket(AF_INET, SOCK_STREAM, 0)
            guard client >= 0 else { throw AppCheckFailure("Missing test client") }
            defer { close(client) }
            let connected = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, length) }
            }
            guard connected == 0 else { throw AppCheckFailure("Cannot connect to loopback") }
            let peer = accept(server, nil, nil)
            guard peer >= 0 else { throw AppCheckFailure("No test stream") }
            defer { close(peer) }
            do {
                try await Connections.check([port], allowReconnect: false, attempts: 2, pause: {})
                throw AppCheckFailure("An active stream must defer the proxy switch")
            } catch Connections.Failure.inUse {}
            var message: UInt8 = 91, received: UInt8 = 0
            try expect(write(client, &message, 1) == 1 && read(peer, &received, 1) == 1 && received == message,
                       "The original connection still transports bytes after deferral")
        }
        try await Connections.check([port], allowReconnect: false, attempts: 2, pause: {})
        do {
            try await Connections.check([port, port + 1], allowReconnect: false, attempts: 2,
                                        busy: { $0 != port }, pause: {})
            throw AppCheckFailure("An alias can have a stream while the main port is quiet")
        } catch Connections.Failure.inUse {}
        try await Connections.check([port], allowReconnect: true, attempts: 2, busy: { _ in true }, pause: {})
        do {
            try await Connections.check([port], allowReconnect: true, busy: { _ in
                try Connections.inUse(snapshot: "")
            })
            throw AppCheckFailure("A failed probe is never evidence of an idle listener")
        } catch Connections.Failure.unavailable {}
        do {
            try await Connections.check([port], allowReconnect: false, busy: { _ in false },
                                        pause: { throw CancellationError() })
            throw AppCheckFailure("A cancelled wait cannot authorize a switch")
        } catch is CancellationError {}
        var observations = 0
        var elapsed = Duration.zero
        await Connections.drain(busy: {
            observations += 1
            if observations == 11 { throw Connections.Failure.unavailable }
            return observations < 10 || observations == 13
        }, serving: { observations < 16 }, pause: { elapsed += $0 })
        try expect(observations == 15 && elapsed > .seconds(25),
                   "No 25-second cutoff, even across failed checks and brief gaps between streams")
    }

    private static func requestChecks() throws {
        let commit = String(repeating: "a", count: 40)
        func valid(_ args: [String], parent: pid_t = 81, uid: uid_t = 501, effective: uid_t = 501) -> Bool {
            Worker.ReleaseRequest(args, parentPID: parent, uid: uid, effectiveUID: effective) != nil
        }
        let request = ["--apply-release", "81", commit]
        try expect(valid(request) && !valid(request, parent: 82) && !valid(request, uid: 0, effective: 0) &&
                   !valid(request, effective: 502), "Only a direct, unprivileged parent can request a release")
        try expect(Worker.ReleaseRequest(request, parentPID: 81, uid: 501, effectiveUID: 501)?.allowReconnect == false &&
                   Worker.ReleaseRequest(request + ["--reconnect"], parentPID: 81, uid: 501, effectiveUID: 501)?.allowReconnect == true &&
                   !valid(request + ["--reconnect"], parent: 82) && !valid(request + ["--reconnect", "--reconnect"]),
                   "Only a single explicit reconnect option can follow an authenticated request")
        for args in [["--install"], ["--check"], ["--install-from-menu", "81", commit], request + ["/other.app"],
                     ["--apply-release", "081", commit], ["--apply-release", "1", commit],
                     ["--apply-release", "81", "main"], ["--apply-release", "81", commit.uppercased()]] {
            try expect(!valid(args), "Unexpected worker arguments must be rejected before preparing a release")
        }
        try expect(Worker.WorkerFailure.preparing(AppUpdate.Status.changed).rawValue == 2 &&
                   Worker.WorkerFailure.preparing(AppUpdate.Status.buildFailed).rawValue == 3 &&
                   Worker.WorkerFailure.preparing(CancellationError()).rawValue == 4,
                   "Preserve release change, download failure and cancellation as distinct results")
    }

    private static func package(_ build: Int, version: [Int] = [1, 2, 3], signer: Worker.Signer = .adHoc) -> Package {
        let marker = String(build)
        return Package(build: build, version: version, digest: marker, info: Data(marker.utf8),
                       cdhash: String(repeating: "f", count: 40), signer: signer)
    }

    private static func signatureChecks() throws {
        let adHoc = SecCodeSignatureFlags.adhoc.rawValue
        try expect(Worker.Signer(flags: adHoc, team: nil) == .adHoc &&
                   Worker.Signer(flags: 0, team: "ABCDE12345") == .team("ABCDE12345") &&
                   Worker.Signer(flags: 0, team: nil) == nil && Worker.Signer(flags: adHoc, team: "ABCDE12345") == nil,
                   "A missing team alone must never identify a valid ad hoc signature")
        let old = package(70), next = package(71)
        let signed = package(70, signer: .team("ABCDE12345"))
        let sameTeam = package(71, signer: .team("ABCDE12345"))
        let otherTeam = package(71, signer: .team("FGHIJ67890"))
        try expect(old.accepts(next, from: .release, expectedInfo: next.info) &&
                   !old.accepts(next, from: .menu, expectedInfo: next.info) &&
                   !old.accepts(sameTeam, from: .release, expectedInfo: sameTeam.info) &&
                   !signed.accepts(sameTeam, from: .release, expectedInfo: sameTeam.info),
                   "Only an authenticated ad hoc release may replace a public install")
        for origin in [Worker.Origin.console, .menu] {
            try expect(signed.accepts(sameTeam, from: origin, expectedInfo: sameTeam.info) &&
                       !signed.accepts(otherTeam, from: origin, expectedInfo: otherTeam.info) &&
                       !signed.accepts(next, from: origin, expectedInfo: next.info),
                       "A local signing team cannot change or be removed")
        }
        for candidate in [old, package(69, version: [2, 0, 0]), package(72, version: [1, 1, 9])] {
            try expect(!old.accepts(candidate, from: .release, expectedInfo: candidate.info),
                       "Reject repeated builds, lower builds and lower versions independently")
        }
        try expect(!old.accepts(next, from: .release, expectedInfo: old.info),
                   "Accept only the exact verified Info.plist")
    }

    private static func stagingChecks(in root: URL) throws {
        let fm = FileManager.default
        let target = root.appendingPathComponent("Applications/Concertino.app")
        let directory = root.appendingPathComponent("private")
        let candidate = directory.appendingPathComponent("Concertino.app")
        for folder in [target, directory, candidate] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let owned = try Worker.Staging(directory: directory, app: candidate, installed: target)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        do {
            _ = try Worker.Staging(directory: directory, app: candidate, installed: target)
            throw AppCheckFailure("Staging must be private to the installing account")
        } catch ProxyFailure.invalid {}
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try fm.moveItem(at: candidate, to: directory.appendingPathComponent("other"))
        try fm.createSymbolicLink(at: candidate, withDestinationURL: target)
        do {
            _ = try Worker.Staging(directory: directory, app: candidate, installed: target)
            throw AppCheckFailure("A symlink cannot become the candidate application")
        } catch ProxyFailure.invalid {}
        owned.cleanUp()
        try expect(fm.fileExists(atPath: candidate.path) && fm.fileExists(atPath: target.path),
                   "A different directory entry must not be removed by cleanup")
        try fm.removeItem(at: candidate)
        try fm.createDirectory(at: candidate, withIntermediateDirectories: false)
        do {
            let fd = try owned.bundle.openVerified(candidate)
            close(fd)
            throw AppCheckFailure("An unrelated bundle took over the previous path")
        } catch ProxyFailure.changed {}
    }

    private static func idleChecks(in files: MihomoFiles) throws {
        try files.prepare()
        let empty = ProxyLibrary()
        try expect(try Worker.unconfigured(empty, in: files), "A first installation needs no profile or core")
        for flag in [files.pending, files.resume, files.config, files.receipt, files.root.appendingPathComponent("tun-test")] {
            try files.write(Data([1]), to: flag)
            do {
                _ = try Worker.unconfigured(empty, in: files)
                throw AppCheckFailure("An unexpected runtime marker must block the unused-network shortcut")
            } catch is ProxyFailure {}
            try FileManager.default.removeItem(at: flag)
        }
        let lease = try MihomoRuntime.claim(.worker, in: files)
        defer { close(lease) }
        do {
            _ = try Worker.unconfigured(empty, in: files)
            throw AppCheckFailure("A surviving worker cannot be treated as an unused network")
        } catch ProxyFailure.changed {}
    }

    private enum Outcome: String, CaseIterable {
        case ready, failedToOpen, crashed, uncertain, changedPackage, failedRecovery
    }

    private static func transaction(_ outcome: Outcome, in root: URL) async throws {
        let fm = FileManager.default
        let installed = root.appendingPathComponent("Applications/Concertino.app")
        let staging = root.appendingPathComponent("private")
        let staged = staging.appendingPathComponent("Concertino.app")
        let old = package(70), next = package(71)
        func info(_ app: URL) -> URL { app.appendingPathComponent("Contents/Info.plist") }
        for (target, value) in [(installed, old), (staged, next)] {
            try fm.createDirectory(at: target.appendingPathComponent("Contents"), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try value.info.write(to: info(target))
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staging.path)
        let backup = try Worker.Staging(directory: staging, app: staged, installed: installed)
        let job = try Worker.Installation(installed: installed, staged: staged, origin: .release, expectedInfo: next.info) {
            url, destination in
            guard destination == (url == installed) else { throw AppCheckFailure("Incorrect package role") }
            let data = try Data(contentsOf: info(url))
            if data == old.info { return old }
            if data == next.info { return next }
            throw ProxyFailure.changed
        }
        var launches: [Int] = []
        do {
            try await Worker.installIdle(job, isolated: {}, start: { package in
                launches.append(package.build)
                try expect(try Data(contentsOf: info(installed)) == package.info,
                           "The expected bundle must be in place before launch")
                if package == old {
                    if outcome == .failedRecovery { throw ProxyFailure.start }
                    return
                }
                if outcome == .failedToOpen || outcome == .uncertain { throw ProxyFailure.start }
                if outcome == .changedPackage { try Data([0]).write(to: info(staged)) }
                var running = true
                try await Worker.confirmLaunch(running: { running }, ready: { true }, verify: { try job.verify() }) {
                    try expect(!job.state.canCleanUp, "The backup must survive until after the startup check")
                    if outcome == .crashed || outcome == .failedRecovery { running = false }
                }
            }, safeToRecover: { outcome != .uncertain })
            try expect(outcome == .ready, "Installation succeeded after a failed launch")
        } catch is ProxyFailure {
            try expect(outcome != .ready, "A stable new application must finish updating")
        }
        switch outcome {
        case .ready:
            try expect(job.state == .ready && launches == [71], "Launch the replacement once")
        case .failedToOpen, .crashed:
            try expect(job.state == .recovered && launches == [71, 70], "Reopen the original after a confirmed failure")
        case .uncertain, .changedPackage:
            try expect(job.state == .swapped && launches == [71], "An uncertain state must not trigger another launch")
        case .failedRecovery:
            try expect(job.state == .rolledBack && launches == [71, 70], "Never loop when recovery itself fails")
        }
        if job.state.canCleanUp { backup.cleanUp() }
        let keep = outcome == .uncertain || outcome == .changedPackage || outcome == .failedRecovery
        try expect(fm.fileExists(atPath: staged.path) == keep, "Preserve unresolved exchanges for recovery")
        let restored = outcome == .failedToOpen || outcome == .crashed || outcome == .failedRecovery
        try expect(try Data(contentsOf: info(installed)) == (restored ? old.info : next.info),
                   "The installed copy must agree with the verified transaction state")
    }
}

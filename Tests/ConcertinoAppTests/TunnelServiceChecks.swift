import AppKit
import Darwin
import Security
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

/// No setup, system daemon, route changes or live credentials in CI.
@MainActor enum TunnelServiceChecks {
    static func run(_ files: MihomoFiles) async throws {
        try contract()
        try descriptors(files)
        try await settings(files)
        try await recovery(files)
    }

    private static func contract() throws {
        let pin = String(repeating: "ab", count: 20)
        guard let job = TunnelRegistration(uid: 501, client: pin),
              let team = TunnelRegistration(uid: 502, client: "A012345678") else {
            throw AppCheckFailure("Missing valid TUN identities")
        }
        try expect(job.requirement.contains("cdhash H\"\(pin)\"") && team.requirement.contains("anchor apple generic")
                  && team.requirement.contains("certificate leaf[subject.OU]") && team.label != job.label,
                  "Pin ad hoc clients exactly and separate console accounts")
        for registration in [job, team] {
            var requirement: SecRequirement?
            try expect(SecRequirementCreateWithString(registration.requirement as CFString, [], &requirement) == errSecSuccess,
                       "The XPC code signing requirement must parse")
        }
        for client in ["", "concertino", "bad pin", "ABC123456'", "../..", pin + "\n", String(repeating: "x", count: 40)] {
            try expect(TunnelRegistration(uid: 501, client: client) == nil, "Reject non-canonical service identities")
        }
        try expect(TunnelRegistration(uid: 0, client: pin) == nil && TunnelRegistration(uid: .max, client: pin) == nil,
                   "The service may only be enrolled for an ordinary account")
        let manifest = try PropertyListSerialization.propertyList(from: job.manifest(), format: nil) as? [String: Any]
        try expect(manifest?["MachServices"] as? [String: Bool] == [job.label: true] &&
                   manifest?["ProgramArguments"] as? [String] == [job.executable, "serve", "501", pin] &&
                   manifest?["RunAtLoad"] == nil && manifest?["KeepAlive"] == nil &&
                   manifest?["EnvironmentVariables"] == nil && !job.executable.contains(".."),
                   "Only launch on demand, without a login trigger, shell or client-selected executable")
        for (device, port, dns) in [("utun19", 1080, 17898), ("utun199", 1080, 17898), ("utun020", 1080, 17898),
                                    ("utun29\n", 1080, 17898), ("tun20", 1080, 17898), ("utun20", 80, 17898),
                                    ("utun20", 65536, 17898), ("utun20", 17997, 17997), ("utun20", 1080, 53),
                                    ("utun20", 1080, 17999)] {
            let p = TunnelParameters(device: device, port: port, dnsPort: dns)
            try expect(try p.configuration() == nil && p.index == nil, "Invalid bridge fields must not reach Mihomo")
        }
        let payload = Data("test executable".utf8)
        let staging = URL(fileURLWithPath: "/private/tmp/installer's test; file")
        for install in [true, false] {
            let plan = TunnelService.setupCommand(registration: job, staging: staging, payload: payload, install: install)
            try expect(plan.contains(MihomoFiles.digest(payload)) &&
                       plan.contains((install ? "install" : "remove") + " 501 " + pin) &&
                       !plan.contains("sudoers") && !plan.contains("bridge.json") && !plan.contains("profiles.json"),
                       "Bind installer bytes and owner without including a profile or bridge configuration")
        }
    }

    private static func descriptors(_ files: MihomoFiles) throws {
        try files.prepare()
        let lease = files.root.appendingPathComponent("test-lease")
        try files.write(Data(), to: lease)
        let handle = try FileHandle(forReadingFrom: lease)
        defer { try? handle.close() }
        try expect(TunnelFiles.valid(handle, uid: getuid(), lease: true) &&
                   !TunnelFiles.valid(handle, uid: uid_t.max, lease: true) &&
                   !TunnelFiles.valid(handle, uid: getuid(), lease: false),
                   "Reject foreign leases and empty executables")
        let alias = files.root.appendingPathComponent("test-lease-alias")
        try FileManager.default.linkItem(at: lease, to: alias)
        try expect(!TunnelFiles.valid(handle, uid: getuid(), lease: true), "Reject hard-linked leases")
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.removeItem(at: lease)
        try files.write(Data(), to: lease)
        try expect(!TunnelFiles.valid(handle, uid: getuid(), lease: true),
                   "A new file with the same name cannot revive a stopped session")
        let readPipe = Pipe().fileHandleForReading
        try expect(!TunnelFiles.valid(readPipe, uid: getuid(), lease: false), "Reject pipes before attempting a blocking read")
        let binary = files.root.appendingPathComponent("unverified")
        let copy = files.root.appendingPathComponent("rejected-copy")
        try files.write(Data("fake".utf8), to: binary, mode: 0o700)
        let untrusted = try FileHandle(forReadingFrom: binary)
        defer { try? untrusted.close() }
        do {
            try TunnelFiles.copyCore(untrusted, uid: getuid(), to: copy)
            throw AppCheckFailure("Unverified core accepted")
        } catch let failure as CocoaError {
            try expect(failure.code == .executableNotLoadable && access(copy.path, X_OK) != 0,
                       "An unknown executable must not gain execution permission")
        }
    }

    private static func settings(_ files: MihomoFiles) async throws {
        var systemWrites = 0, tunnelWrites = 0, reject = true, available = true
        var state = TunnelService.State.absent
        let proxy = NetworkProxy(files: files, script: files.root, advisor: RouteAdvisor()) { _ in }
        let items = ProxySettingsDraft.SystemItems(read: { _ in .notRegistered },
            write: { _, _ in systemWrites += 1 }, tunnel: { state }, verifyTunnel: { available },
            changeTunnel: { enabled in
                tunnelWrites += 1
                if reject { throw ProxyFailure.tunnelSetup }
                state = enabled ? .installed : .absent
            })
        let draft = ProxySettingsDraft(proxy: proxy, items: items)
        draft.refreshItems()
        draft.finish {}
        try expect(!draft.edited && tunnelWrites == 0 && systemWrites == 0, "Opening settings must not install a service")
        draft.changeTunnel(true)
        draft.changeTunnel(true)
        _ = await draft.saveTask?.value
        try expect(tunnelWrites == 1 && draft.tunnelStatus == .absent && draft.error != nil,
                   "A cancelled prompt cannot retry or register silently")
        reject = false
        draft.changeTunnel(true)
        _ = await draft.saveTask?.value
        for _ in 0..<20 where !draft.tunnelVerified { await Task.yield() }
        try expect(draft.tunnelVerified && !proxy.tunEnabled && !proxy.running && systemWrites == 0,
                   "An approved service is separate from opening a tunnel or starting a core")
        available = false
        draft.refreshItems()
        for _ in 0..<20 where draft.tunnelStatus == .installed { await Task.yield() }
        try expect(!draft.tunnelVerified && draft.tunnelStatus == .update && tunnelWrites == 2,
                   "Fail closed when registration exists but the signed endpoint cannot answer")
        state = .disabled
        draft.refreshItems()
        draft.changeTunnel(true)
        try expect(draft.needsApproval && !draft.tunnelVerified && tunnelWrites == 2,
                   "Never reinstall over a user-disabled service")
        draft.changeTunnel(false)
        _ = await draft.saveTask?.value
        try expect(tunnelWrites == 3 && draft.tunnelStatus == .absent && !proxy.tunEnabled && systemWrites == 0,
                   "Removing the TUN service leaves proxy and login registrations alone")
    }

    @MainActor private final class Service {
        var issue = ProxyFailure.tunnelService
        var cancel = false
        var installs = 0

        func check() throws { throw issue }
        func repair() throws {
            installs += 1
            if cancel { throw ProxyFailure.tunnelSetup }
        }
    }

    private static func recovery(_ files: MihomoFiles) async throws {
        let service = Service()
        let access = NetworkProxy.Access(
            checkTunnel: { try await service.check() },
            installTunnel: { try await service.repair() },
            startTunnel: { _, _, _ in throw AppCheckFailure("Repair must never open a tunnel") })
        let proxy = NetworkProxy(files: files, script: files.root, advisor: RouteAdvisor(), access: access) { _ in }
        let original = proxy.library
        var dialogs = 0
        for lang in AppLanguage.allCases {
            var labels: [String] = []
            await TunnelRecovery.enable(proxy, in: lang) { alert in
                dialogs += 1
                labels = alert.buttons.map(\.title)
                return false
            }?.value
            try expect(labels == [lang.text("Repair"), lang.text("Cancel")] && proxy.failure == .tunnelService &&
                       service.installs == 0, "A failed TUN request offers a localized repair and respects Cancel")
        }
        let pending = TunnelRecovery.repair.apply(to: proxy)
        let duplicate = proxy.repairTunnelService()
        await pending?.value
        try expect(pending != nil && duplicate == nil && service.installs == 1 && proxy.failure == nil &&
                   proxy.repairTunnelService() == nil, "Coalesce clicks and ignore a stale Repair button")

        service.cancel = true
        await TunnelRecovery.enable(proxy, in: .english) { _ in dialogs += 1; return true }?.value
        try expect(proxy.failure == .tunnelSetup && service.installs == 2 &&
                   dialogs == AppLanguage.allCases.count + 1, "Cancelling administrator approval must not reopen the dialog")
        service.cancel = false
        await TunnelRecovery.enable(proxy, in: .english) { _ in dialogs += 1; return true }?.value
        try expect(proxy.failure == nil && service.installs == 3 && !proxy.tunEnabled && !proxy.running &&
                   proxy.library == original, "Repair directly from the dialog without changing proxy settings")

        service.issue = .tunnelApproval
        var action = ""
        await TunnelRecovery.enable(proxy, in: .english) { alert in
            action = alert.buttons.first?.title ?? ""
            return false
        }?.value
        try expect(action == "Open System Settings" && service.installs == 3 && proxy.repairTunnelService() == nil,
                   "A disabled service needs system approval, never reinstallation")
        let draft = ProxySettingsDraft(proxy: proxy, items: .init(read: { _ in .notRegistered },
            tunnel: { .installed }, verifyTunnel: { true }))
        draft.refreshTunnel()
        for _ in 0..<20 where !draft.tunnelVerified { await Task.yield() }
        try expect(proxy.failure == nil, "Verified recovery in settings clears the stale warning")
        service.issue = .restore
        await TunnelRecovery.enable(proxy, in: .english) { _ in dialogs += 1; return true }?.value
        proxy.clearTunnelServiceFailure()
        try expect(proxy.failure == .restore && dialogs == AppLanguage.allCases.count + 2 && service.installs == 3,
                   "A proxy restoration error cannot prompt for TUN repair or be cleared by it")
    }
}

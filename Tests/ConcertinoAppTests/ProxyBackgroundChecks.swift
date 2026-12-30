import Foundation
import ServiceManagement
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

/// Exercise the same requests the signed agent performs without registering
/// anything, invoking networksetup or touching a live network service.
enum ProxyBackgroundChecks {
    final class Adapter {
        let service = UUID().uuidString
        let port = 18443
        var otherNetwork = false
        var settings = ["ExceptionsList": ["*.local"], "HTTPSPort": 0, "ProxyAutoConfigEnable": 0] as [String: Any]
        var listener = true
        var authenticated = false
        var deny: Int?
        var switched: Int?
        var foreign: Int?
        var writes = 0
        var ignored = false

        func capture() throws -> SystemProxy.Receipt {
            try SystemProxy.capture(settings, service: service, enabled: true, port: port)
        }

        var agent: BackgroundProxyChange {
            BackgroundProxyChange(read: { id in
                guard id == self.service else { throw ProxyFailure.changed }
                return .init(name: "USB & Wi-Fi", settings: self.settings)
            }, primary: { self.otherNetwork ? nil : self.service }, tool: run, owns: { self.listener && $0 == self.port })
        }

        private func run(_ args: [String]) throws -> String {
            guard args.count >= 2, args[1] == "USB & Wi-Fi" else { throw AppCheckFailure("Unexpected service") }
            let state = args[0].hasSuffix("state")
            let flag = String(args[0].dropFirst(4).dropLast(state ? 5 : 0))
            let names = ["webproxy": "HTTP", "securewebproxy": "HTTPS", "socksfirewallproxy": "SOCKS"]
            guard let kind = names[flag] else { throw AppCheckFailure("Unexpected networksetup command") }
            if args[0].hasPrefix("-get") { return "Authenticated Proxy Enabled: \(authenticated ? 1 : 0)\n" }
            writes += 1
            if deny == writes { return "Permission denied" }
            if ignored { return "" }
            if state {
                guard args.count == 3, ["on", "off"].contains(args[2]) else { throw AppCheckFailure("Bad state") }
                settings[kind + "Enable"] = args[2] == "on" ? 1 : 0
            } else {
                guard Array(args.dropFirst(2)) == ["127.0.0.1", String(port), "off"] else {
                    throw AppCheckFailure("Only a local endpoint is allowed")
                }
                settings[kind + "Proxy"] = "127.0.0.1"
                settings[kind + "Port"] = port
                settings[kind + "Enable"] = 1
            }
            if switched == writes { otherNetwork = true }
            if foreign == writes { settings["HTTPPort"] = port + 2 }
            return ""
        }
    }

    /// Simulate stale launchd state after replacing an ad-hoc signed app.
    /// No real registration or system proxy change is performed here.
    private static func upgrades() throws {
        typealias State = SMAppService.Status
        func check(_ replies: [Bool], previous: String? = "older", installing: Bool = false,
                   initial: State = .enabled, revokedAt: Int? = nil, removed: State = .notRegistered,
                   registered: State = .enabled, failure: String? = nil,
                   expected: Bool, calls expectedCalls: String) throws {
            var state = initial, calls = "", replies = replies
            let test = ProxyBackground.AgentCheck(status: { state }, ping: {
                calls += "p"
                if calls.count == revokedAt { state = .requiresApproval }
                return replies.isEmpty ? false : replies.removeFirst()
            }, refreshBundle: {
                calls += "r"
                if calls.count == revokedAt { state = .requiresApproval }
                return failure != "r"
            }, unregister: {
                calls += "-"
                if failure == "-" { throw ProxyFailure.authorization }
                state = removed
            }, register: {
                calls += "+"
                if failure == "+" { throw ProxyFailure.authorization }
                state = registered
            })
            let connected = test.connect(previous: previous, current: "current", installing: installing)
            try expect(connected == expected && calls == expectedCalls, "Unexpected agent refresh \(calls), \(connected)")
        }
        for status: State in [.notFound, .notRegistered, .requiresApproval] {
            try check([], initial: status, expected: false, calls: "")
            try check([], installing: true, initial: status, expected: false, calls: "")
        }
        try check([true], previous: nil, expected: true, calls: "p")
        try check([false], previous: nil, expected: false, calls: "p")
        try check([false], previous: "current", expected: false, calls: "p")
        try check([true], expected: true, calls: "p")
        try check([false, true], expected: true, calls: "prp")
        try check([false, false, true], expected: true, calls: "prp-+p")
        try check([false, false, true], previous: nil, installing: true, expected: true, calls: "prp-+p")
        try check([false, false], revokedAt: 1, expected: false, calls: "p")
        try check([false, false], revokedAt: 2, expected: false, calls: "pr")
        try check([false, false], revokedAt: 3, expected: false, calls: "prp")
        try check([false], failure: "r", expected: false, calls: "pr")
        try check([false, false], removed: .requiresApproval, expected: false, calls: "prp-")
        try check([false, false], registered: .requiresApproval, expected: false, calls: "prp-+")
        try check([false, false], failure: "-", expected: false, calls: "prp-")
        try check([false, false], failure: "+", expected: false, calls: "prp-+")
        try check([false, false, false], expected: false, calls: "prp-+p")
        try check([false, false, true], revokedAt: 6, expected: false, calls: "prp-+p")
    }

    static func delayedChecks() async throws {
        func run(known: Bool = true, ready: Bool = false, enabled: Bool = true,
                 revoked: Bool = false, cancelled: Bool = false, _ expected: String) async throws {
            var allowed = enabled, calls = ""
            await ProxyBackground.verifyUpgrade(known: known, eligible: { allowed }, verify: {
                calls += "p"
                return ready
            }, wait: {
                calls += "w"
                if revoked { allowed = false }
                if cancelled { throw CancellationError() }
            })
            try expect(calls == expected, "Unexpected background retry sequence \(calls)")
        }
        try await run(enabled: false, "")
        try await run(known: false, "p")
        try await run(ready: true, "p")
        try await run(revoked: true, "pw")
        try await run(cancelled: true, "pw")
        try await run("pwp")
    }

    static func run(profile: ProxyProfile) throws {
        try upgrades()
        typealias Change = BackgroundProxyChange
        let adapter = Adapter(), port = adapter.port, service = adapter.service
        let record = try adapter.capture()
        let live = SystemProxy.applying(to: adapter.settings, port: port)
        let initiallyOff = try SystemProxy.capture(adapter.settings, service: service, enabled: false, port: port)
        try expect(SystemProxy.quotaPort(record, service: service, settings: live, owner: { _ in getpid() }) == port &&
                   SystemProxy.quotaPort(initiallyOff, service: service, settings: live, owner: { _ in getpid() }) == port &&
                   SystemProxy.quotaPort(record, service: service, settings: live, owner: { _ in 1 }) == nil &&
                   SystemProxy.quotaPort(record, service: nil, settings: live, owner: { _ in getpid() }) == nil &&
                   SystemProxy.quotaPort(record, service: service, settings: adapter.settings, owner: { _ in getpid() }) == nil,
                   "Quota requests may inherit only this app's current system proxy")
        try expect(Change.eligible(record) && !Change.inactive(adapter.settings, port: port, requireEndpoint: true),
                   "Blank settings are eligible only for an explicit first connection")
        for key in SystemProxy.keys {
            var other = adapter.settings
            if key.hasSuffix("Proxy") { other[key] = "other.invalid" }
            else { other[key] = key.hasSuffix("Port") ? port + 1 : 1 }
            let invalid = try SystemProxy.capture(other, service: service, enabled: true, port: port)
            try expect(!Change.eligible(invalid), "Reject active or unrelated endpoint \(key)")
        }
        for bad in [-1, 0, 53, 1023, 65536, Int.max] {
            let invalid = try SystemProxy.capture([:], service: service, enabled: true, port: bad)
            try expect(!Change.eligible(invalid), "Reject invalid or privileged ports")
        }
        var library = ProxyLibrary()
        library.port = port
        library.update(profile)
        let settings = SystemProxy.applying(to: adapter.settings, port: port)
        try expect(!library.canReclaim(record, settings: settings, service: service), "No implicit startup approval")
        library.resumeService = service
        try expect(library.resumes(on: service) && !library.resumes(on: nil) &&
                   !library.resumes(on: UUID().uuidString),
                   "The updater must not start building on a different primary service")
        try expect(library.canReclaim(record, settings: settings, service: service) &&
                   !library.canReclaim(record, settings: settings, service: UUID().uuidString) &&
                   !library.canReclaim(record, settings: adapter.settings, service: service),
                   "Recover only an exact, recorded endpoint on the same service")
        let saved = try PropertyListEncoder().encode(record)
        let relay = UpdateRelay(port: port + 1, owner: 77, receipt: saved)
        let temporary = SystemProxy.applying(to: adapter.settings, port: relay.port)
        var manual = library
        manual.resumeService = nil
        let owner: (Int) -> pid_t? = { $0 == relay.port ? 77 : nil }
        try expect(manual.canTransfer(record, settings: settings, service: service) &&
                   !manual.canTransfer(record, settings: temporary, service: service) &&
                   !manual.canTransfer(record, settings: settings, service: UUID().uuidString) &&
                   !manual.canTransfer(record, settings: adapter.settings, service: service) &&
                   !manual.canReclaim(record, settings: settings, service: service) &&
                   !manual.canReclaim(record, settings: temporary, service: service) &&
                   manual.canReclaim(record, settings: temporary, service: service, relay: relay, listener: owner) &&
                   !manual.canReclaim(record, settings: temporary, service: service, relay: relay, listener: { _ in 99 }) &&
                   !manual.canReclaim(record, settings: settings, service: service, relay: relay, listener: owner) &&
                   !manual.canReclaim(record, settings: temporary, service: nil, relay: relay, listener: owner) &&
                   !manual.resumes(on: service) && manual.resumeService == nil,
                   "An explicit relay may continue a live proxy without enabling ordinary login resumption")
        try expect(manual.needsLegacyLaunch(build: 71, service: service) &&
                   !manual.needsLegacyLaunch(build: 72, service: service) &&
                   !library.needsLegacyLaunch(build: 71, service: service) &&
                   library.needsLegacyLaunch(build: 46, service: service),
                   "Only clients unable to accept a relay need a legacy recovery launch")
        manual.resumeService = UUID().uuidString
        try expect(!manual.canTransfer(record, settings: settings, service: service) &&
                   !manual.canReclaim(record, settings: temporary, service: service, relay: relay, listener: owner),
                   "Never transfer a proxy saved for a different network")
        try expect(UpdateRelay.decode(relay.argument, receipt: saved)?.port == relay.port &&
                   UpdateRelay.decode(relay.argument, receipt: Data()) == nil &&
                   UpdateRelay.decode("0:1:bad", receipt: saved) == nil &&
                   UpdateRelay.decode(relay.argument + ":", receipt: saved) == nil,
                   "Bind a launch hint to the original proxy receipt")
        try expect(relay.matches(temporary, record: record, listener: { $0 == relay.port ? 77 : nil }) &&
                   !relay.matches(temporary, record: record, listener: { _ in 78 }) &&
                   !relay.matches(settings, record: record, listener: { _ in 77 }) &&
                   !library.canReclaim(record, settings: temporary, service: service) &&
                   !library.canReclaim(record, settings: temporary, service: nil, relay: relay),
                   "A different service, ordinary launch or unrelated worker cannot authorize a handoff")
        library.startOnLaunch = false
        try expect(!library.resumes(on: service), "A saved service alone cannot authorize an update")
        try expect(!library.canReclaim(record, settings: settings, service: service) &&
                   !library.canTransfer(record, settings: settings, service: service) &&
                   !library.canReclaim(record, settings: temporary, service: service, relay: relay, listener: owner),
                   "Respect startup opt-out during upgrades too")
        var transfer = record
        transfer.localPort = 17999
        try expect(!Change.eligible(transfer), "A handoff needs its own restoration path")
        adapter.authenticated = true
        try expect(adapter.agent.perform(.enable, record: record) != .success && adapter.writes == 0, "No password changes")
        adapter.authenticated = false
        adapter.listener = false
        try expect(adapter.agent.perform(.enable, record: record) == .changed && adapter.writes == 0, "Require listener ownership")
        adapter.listener = true
        adapter.otherNetwork = true
        try expect(adapter.agent.perform(.enable, record: record) == .changed && adapter.writes == 0, "Do not follow a service switch")
        adapter.otherNetwork = false
        try expect(adapter.agent.perform(.verify, record: record) == .changed && adapter.writes == 0, "Verification cannot activate")
        for _ in 0..<12 {
            let next = try adapter.capture()
            try expect(adapter.agent.perform(.enable, record: next) == .success &&
                       SystemProxy.matches(adapter.settings, port: port), "Enable all three protocols")
            try expect(adapter.agent.perform(.verify, record: next) == .success, "Verify without changing endpoints")
            try expect(adapter.agent.perform(.disable, record: next) == .success &&
                       Change.inactive(adapter.settings, port: port, requireEndpoint: true) &&
                       adapter.settings["ExceptionsList"] as? [String] == ["*.local"], "Disable preserves unrelated preferences")
        }
        try expect(!(try adapter.capture().sameSettings(as: record)), "A stale release cannot authorize a new setup")
        for failure in 1...3 {
            for denied in [true, false] {
                let test = Adapter()
                if denied { test.deny = failure } else { test.switched = failure }
                let result = test.agent.perform(.enable, record: try test.capture())
                try expect(result != .success && Change.inactive(test.settings, port: port),
                           "Recover on denial or service switch at step \(failure)")
            }
            let race = Adapter()
            race.foreign = failure
            try expect(race.agent.perform(.enable, record: try race.capture()) != .success &&
                       race.settings["HTTPPort"] as? Int == port + 2 &&
                       race.settings["HTTPEnable"] as? Int == 1, "Preserve a concurrent edit")
        }
        let ignored = Adapter()
        ignored.ignored = true
        try expect(ignored.agent.perform(.enable, record: try ignored.capture()) == .unavailable, "Read back after exit zero")
        let partial = Adapter()
        let before = try partial.capture()
        partial.settings = settings
        partial.deny = 2
        try expect(partial.agent.perform(.disable, record: before) == .uncertain, "Do not stop a partially released listener")
        partial.deny = nil
        try expect(partial.agent.perform(.disable, record: before) == .success &&
                   Change.inactive(partial.settings, port: port), "A later release can finish safely")
    }
}

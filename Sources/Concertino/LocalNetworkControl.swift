import ConcertinoCore
import CryptoKit
import Foundation

extension LocalControl {
    // A server ID contains its SSH user, host and port. Do not put it in
    // the command stream, tool results or the approval's operation name.
    private static func serverID(_ server: VPSEndpoint) -> String {
        SHA256.hash(data: Data(server.id.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private static func serverName(_ server: VPSEndpoint) -> String {
        guard !server.name.localizedCaseInsensitiveContains(server.host),
              !server.name.contains("@"), !server.name.contains("://") else { return "VPS" }
        return server.name
    }

    nonisolated private static func safeLabel(_ value: String) -> String {
        guard !value.contains("://"), !value.contains("@"), !value.contains("?"),
              !value.localizedCaseInsensitiveContains("token=") else { return "[private]" }
        return String(value.prefix(512))
    }

    func networkReport(_ command: LocalCommand) async throws -> Data {
        let network = vps.network
        let current = network.current
        let profile = current?.id.uuidString.lowercased() ?? ""
        func matches(_ value: String) -> Bool { command.query.isEmpty || value.localizedCaseInsensitiveContains(command.query) }
        var result: Object
        switch command.action {
        case .network:
            result = ["running": network.running, "busy": network.locked, "testing": network.testing,
                      "owns_system_proxy": network.ownsSystemProxy, "system_proxy_matches": network.systemMatches,
                      "tunnel": network.tunEnabled, "mode": current?.mode.rawValue ?? "",
                      "automatic": network.automaticGroup != nil, "last_action_failed": network.failure != nil]
        case .profiles:
            result = command.page(network.library.profiles.filter { matches(Self.safeLabel($0.name)) }) { item in
                var row: Object = ["name": Self.safeLabel(item.name), "id": item.id.uuidString.lowercased(),
                                   "current": item.id == current?.id, "mode": item.mode.rawValue,
                                   "subscription": item.subscription != nil, "updated": LocalCommand.timestamp(item.updated),
                                   "nodes": item.nodes.count, "rule_count": item.ruleCount]
                if let bytes = item.quota?.remainingBytes { row["remaining_bytes"] = bytes }
                return row
            }
        case .vps:
            result = command.page(vps.servers.filter { matches(Self.serverName($0)) }) { server in
                var row: Object = ["id": Self.serverID(server), "name": Self.serverName(server),
                                   "testing": vps.testing == server.id]
                if let last = vps.history[server.id]?.first {
                    row["checked"] = LocalCommand.timestamp(last.id)
                    row["ping_loss"] = last.measuredPingLoss
                    row["tcp_ms"] = Array(last.tcpMilliseconds.filter(\.isFinite).prefix(20))
                }
                return row
            }
        case .nodes:
            let choices = network.selectors.map { ($0, network.choice($0)) }
            let delays = network.delays
            return try await Task.detached(priority: .utility) {
                let rows = choices.flatMap { group, choice in
                    group.proxies.map { (group.name, $0, choice == $0) }
                }.filter { row in
                    command.query.isEmpty || Self.safeLabel(row.0).localizedCaseInsensitiveContains(command.query)
                        || Self.safeLabel(row.1).localizedCaseInsensitiveContains(command.query)
                }
                var data = command.page(rows) { entry in
                    var row: Object = ["group": Self.safeLabel(entry.0), "name": Self.safeLabel(entry.1), "selected": entry.2]
                    switch delays[entry.1] {
                    case .milliseconds(let n): row["delay_ms"] = n
                    case .timeout: row["test"] = "timeout"
                    case .error: row["test"] = "failed"
                    case nil: break
                    }
                    return row
                }
                data["profile"] = profile
                return try LocalCommand.encode(data)
            }.value
        case .rules:
            // Rule collections can contain tens of thousands of lines.
            // Filter the immutable snapshot off the main thread.
            return try await Task.detached(priority: .utility) {
                let rows = (current?.effectiveRules ?? []).enumerated().filter {
                    command.query.isEmpty || Self.safeLabel($0.element).localizedCaseInsensitiveContains(command.query)
                }
                var data = command.page(rows) { row in ["rule": row.offset + 1, "text": Self.safeLabel(row.element)] }
                data["profile"] = profile
                return try LocalCommand.encode(data)
            }.value
        default: throw LocalTransport.invalid
        }
        if command.action != .vps { result["profile"] = profile }
        return try LocalCommand.encode(result)
    }

    func networkChange(_ command: LocalCommand) throws -> Proposal {
        let network = vps.network, target = command.target, value = command.value
        let enable = value == "on"
        let invalid = Failure("Network action or target unavailable. " + command.action.hint)
        let failed = Failure("The action could not be verified. Check the current state before continuing.")
        guard !network.locked, !network.testing, vps.testing == nil, command.action.scope == .network else { throw invalid }
        if command.action == .test {
            guard let server = vps.servers.first(where: { Self.serverID($0) == target }) else { throw invalid }
            let last = vps.history[server.id]?.first?.id
            return Proposal([Self.serverName(server), target], binding: [server.id]) { [vps] in
                guard let task = vps.refresh(.server(server)) else { throw invalid }
                await task.value
                guard !task.isCancelled, let sample = vps.history[server.id]?.first, sample.id != last else { throw failed }
            }
        }
        guard let current = network.current else { throw invalid }
        let binding = [current.id.uuidString, String(network.revision), String(network.running),
                       String(network.ownsSystemProxy), String(network.tunEnabled)]
        let label = Self.safeLabel(current.name)
        let toggle = store.language.text(enable ? "On" : "Off")
        func change(_ details: [String], using start: @escaping @MainActor () -> Task<Void, Never>?,
                    check: @escaping @MainActor () -> Bool) -> Proposal {
            Proposal(details, binding: binding) {
                guard let task = NetworkProxy.$offerCoreDownload.withValue(false, operation: start) else { throw invalid }
                await task.value
                if network.failure == .coreRequired {
                    throw Failure("Install or verify Mihomo in Concertino’s Network settings first.")
                }
                guard !task.isCancelled, network.failure == nil, check() else { throw failed }
            }
        }
        switch command.action {
        case .measure:
            guard network.canTestNodes, target.isEmpty || current.nodes.contains(target) else { throw invalid }
            return change([label, target.isEmpty ? store.language.text("All") : target], using: {
                network.testNodes(only: target.isEmpty ? nil : target)
            }, check: { target.isEmpty ? !network.delays.isEmpty : network.delays[target] != nil })
        case .use, .update:
            guard let id = UUID(uuidString: target), let item = network.library.profiles.first(where: { $0.id == id }) else {
                throw invalid
            }
            let name = Self.safeLabel(item.name)
            if command.action == .use {
                guard id != current.id else { throw invalid }
                return change([label + " → " + name, target], using: { network.use(id) }, check: { network.current?.id == id })
            }
            guard item.subscription != nil, network.refreshingUsage == nil else { throw invalid }
            return change([name, target], using: { network.refresh(id) }, check: {
                network.library.profiles.first(where: { $0.id == id })?.updated != item.updated
            })
        case .mode:
            guard let mode = ProxyMode(rawValue: value), UUID(uuidString: target) == current.id, mode != current.mode else { throw invalid }
            return change([label, current.mode.title + " → " + mode.title], using: {
                network.change(mode: mode, profileID: current.id)
            }, check: { network.current?.mode == mode })
        case .addRule, .removeRule:
            guard UUID(uuidString: target) == current.id, Self.safeLabel(value) == value else { throw invalid }
            let edit: ProxyProfile.RuleEdit
            var details = [label]
            if command.action == .removeRule {
                guard let index = command.fields["rule"].flatMap(Int.init), index > 0, index <= current.ruleCount,
                      current.ruleList[index - 1] == value else { throw invalid }
                edit = .remove(index - 1)
                details.append("#\(index)  " + value)
            } else {
                let priority = command.fields["priority"] == "on"
                edit = .add(value, priority: priority)
                if priority { details.append(store.language.text("Priority rules")) }
                details.append(value)
            }
            var expected = current
            do { try expected.editRules(edit) } catch { throw invalid }
            let rules = expected.ruleList
            return change(details, using: { network.editRules(edit, in: current) }, check: { network.current?.ruleList == rules })
        case .select:
            guard let group = network.selectors.first(where: { $0.name == target }), group.proxies.contains(value),
                  Self.safeLabel(value) == value, network.choice(group) != value else { throw invalid }
            return change([label, target, Self.safeLabel(network.choice(group)) + " → " + value], using: {
                network.choose(value, in: group)
            }, check: { network.choice(group) == value })
        case .system:
            guard enable != network.ownsSystemProxy else { throw invalid }
            return change([label, toggle], using: { network.system(enable) }, check: {
                network.ownsSystemProxy == enable && (!enable || network.systemMatches)
            })
        case .tun:
            guard enable != network.tunEnabled else { throw invalid }
            return change([label, toggle], using: { network.tunnel(enable, setup: false) }, check: { network.tunEnabled == enable })
        case .proxy:
            guard enable != network.running else { throw invalid }
            return change([label, toggle], using: { enable ? network.start() : network.stop() }, check: { network.running == enable })
        case .automatic:
            if !enable {
                guard let name = network.automaticGroup, target.isEmpty else { throw invalid }
                return Proposal([label, Self.safeLabel(name), toggle], binding: binding) {
                    network.setAutomatic(false, in: nil)
                    guard network.automaticGroup == nil else { throw failed }
                }
            }
            guard let group = network.selectors.first(where: { $0.name == target }), network.canStartAutomatic(group) else { throw invalid }
            return change([label, target, toggle], using: { network.setAutomatic(true, in: group) }, check: { network.automaticGroup != nil })
        default: throw invalid
        }
    }
}

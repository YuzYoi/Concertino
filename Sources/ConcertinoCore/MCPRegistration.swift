import Darwin
import Foundation

public enum MCPRegistrationState: Equatable {
    case missing, repair, ready
}

public struct MCPRegistration {
    private typealias Object = [String: Any]
    private let home: URL
    private let executable: URL
    private let codexHome: URL
    private let codexCommand: URL?

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                executable: URL, codexHome: URL? = nil, codexCommand: URL? = nil) {
        self.home = home
        self.executable = executable.resolvingSymlinksInPath()
        self.codexHome = codexHome ?? ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".codex")
        self.codexCommand = codexCommand
    }

    public func configFile(_ agent: Agent) -> URL {
        agent == .codex ? codexHome.appendingPathComponent("config.toml")
                        : home.appendingPathComponent(".gemini/config/mcp_config.json")
    }

    private func state(_ entry: Any?, agent: Agent) throws -> MCPRegistrationState {
        guard let entry else { return .missing }
        guard let server = entry as? Object, let path = server["command"] as? String,
              path.hasPrefix("/"), server["url"] == nil, server["serverUrl"] == nil,
              let args = server["args"] as? [String], args.first == "--mcp",
              args.count == 1 || args == ["--mcp", agent.rawValue] else { throw Problem.conflict }
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard url == executable || path.hasSuffix("/Concertino.app/Contents/MacOS/Concertino") else { throw Problem.conflict }
        let enabled = agent == .codex ? server["enabled"] as? Bool != false : server["disabled"] as? Bool != true
        return enabled && url == executable ? .ready : .repair
    }

    /// Inspection is read-only. Writing uses the host's existing entry and only updates
    /// its executable, launch arguments and enable flag.
    public func registration(_ agent: Agent, connect: Bool = false) throws -> MCPRegistrationState {
        if connect && (executable.path.hasPrefix("/Volumes/") || executable.path.contains("/AppTranslocation/")) {
            throw Problem.moveApp
        }
        if agent == .codex {
            do { return try codex(connect: connect) }
            catch is SourceError { throw Problem.client }
        }
        let file = configFile(agent).resolvingSymlinksInPath()
        if connect {
            return try SessionLinks.withLock(at: file.deletingLastPathComponent()) {
                try antigravity(file, connect: true)
            }
        }
        return try antigravity(file, connect: false)
    }

    private func antigravity(_ file: URL, connect: Bool) throws -> MCPRegistrationState {
        let original: Data?
        do { original = try Data(contentsOf: file) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { original = nil }
        var document: Object = [:]
        if let original {
            guard let json = try JSONSerialization.jsonObject(with: original) as? Object else { throw Problem.invalid }
            document = json
        }
        guard document["mcpServers"] == nil || document["mcpServers"] is Object else { throw Problem.invalid }
        var servers = document["mcpServers"] as? Object ?? [:]
        let current = try state(servers["concertino"], agent: .antigravity)
        guard connect && current != .ready else { return current }
        var entry = servers["concertino"] as? Object ?? [:]
        entry["command"] = executable.path
        entry["args"] = ["--mcp", Agent.antigravity.rawValue]
        entry["disabled"] = false
        servers["concertino"] = entry
        document["mcpServers"] = servers
        let bytes = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        // Prepare privately, including on first install, before the atomic rename.
        let fm = FileManager.default
        let temp = file.deletingLastPathComponent().appendingPathComponent(".concertino-" + UUID().uuidString)
        guard fm.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw Problem.write }
        defer { try? fm.removeItem(at: temp) }
        let handle = try FileHandle(forWritingTo: temp)
        try handle.write(contentsOf: bytes + Data([10]))
        try handle.close()
        if original != nil {
            let attrs = try fm.attributesOfItem(atPath: file.path)
            if let mode = attrs[.posixPermissions] { try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: temp.path) }
            guard try Data(contentsOf: file) == original else { throw Problem.changed }
        } else if fm.fileExists(atPath: file.path) { throw Problem.changed }
        guard rename(temp.path, file.path) == 0 else { throw Problem.write }
        return .ready
    }

    private func codex(connect: Bool) throws -> MCPRegistrationState {
        guard connect || FileManager.default.fileExists(atPath: configFile(.codex).path) else { return .missing }
        guard let command = codexCommand ?? CodexAppServer.executable(home: home) else { throw Problem.noCodex }
        if connect {
            try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let rpc = try CodexAppServer(command: command, home: home, codexHome: codexHome)
        defer { rpc.close() }
        _ = try rpc.request("initialize", ["clientInfo": ["name": "concertino_settings", "version": "1"]])
        try rpc.send(["method": "initialized"])
        let snapshot = try rpc.request("config/read", ["includeLayers": true])
        guard let config = snapshot["config"] as? Object else { throw Problem.invalid }
        let servers = config["mcp_servers"] as? Object
        let current = try state(servers?["concertino"], agent: .codex)
        guard connect && current != .ready else { return current }
        let values: Object = ["command": executable.path, "args": ["--mcp", Agent.codex.rawValue], "enabled": true]
        let edits = values.map { ["keyPath": "mcp_servers.concertino." + $0.key, "value": $0.value, "mergeStrategy": "replace"] as Object }
        var params: Object = ["edits": edits]
        let layers = snapshot["layers"] as? [Object] ?? []
        let user = layers.first(where: {
            let name = $0["name"] as? Object
            return name?["type"] as? String == "user" && (name?["profile"] as? String) == nil
        })
        if let version = user?["version"] as? String { params["expectedVersion"] = version }
        guard try rpc.request("config/batchWrite", params)["status"] as? String == "ok" else { throw Problem.write }
        let fresh = try rpc.request("config/read", ["includeLayers": false])
        let updated = (fresh["config"] as? Object)?["mcp_servers"] as? Object
        guard try state(updated?["concertino"], agent: .codex) == .ready else { throw Problem.write }
        return .ready
    }

    public enum Problem: String, LocalizedError {
        case conflict = "Another MCP server already uses the name concertino."
        case invalid = "The MCP configuration could not be read."
        case write = "The client could not save the MCP configuration."
        case changed = "The configuration changed. Try again."
        case moveApp = "Move Concertino to Applications and open it there to connect."
        case noCodex = "Install Codex or its CLI to connect."
        case client = "Codex could not read or update its settings."
        public var errorDescription: String? { rawValue }
    }
}

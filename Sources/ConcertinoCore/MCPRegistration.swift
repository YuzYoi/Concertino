import CTOML
import Darwin
import Foundation

public enum MCPRegistrationState: Equatable {
    case missing, disabled, repair, ready
}

public enum CodexHookStatus: Equatable, Sendable {
    case trusted, needsTrust, disabled, missing, unavailable
}

public enum AntigravityHookStatus: Equatable, Sendable {
    case ready, missing, disabled, unavailable
}

public enum ProjectLinkStatus: Equatable, Sendable {
    case connected, waitingForClients, otherBuild(Agent), hookIssue(CodexHookStatus)
    case antigravityHookIssue(AntigravityHookStatus)

    public init(hook: CodexHookStatus, registeredClients: [Agent: MCPConnection.Activity],
                antigravityHook: AntigravityHookStatus = .ready) {
        guard hook == .trusted else { self = .hookIssue(hook); return }
        guard antigravityHook == .ready else { self = .antigravityHookIssue(antigravityHook); return }
        for agent in Agent.allCases {
            if let status = registeredClients[agent], status == .otherBuild || status == .mixed {
                self = .otherBuild(agent)
                return
            }
        }
        // A registered Codex transport starts on demand. Antigravity must be online.
        self = registeredClients[.codex] != nil && registeredClients[.antigravity] == .current
            ? .connected : .waitingForClients
    }
}

public struct MCPRegistration: Sendable {
    private typealias Object = [String: Any]
    private let home: URL
    private let executable: URL
    private let codexHome: URL
    private let codexCommand: URL?

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                executable: URL, codexHome: URL? = nil, codexCommand: URL? = nil) {
        self.home = home
        self.executable = executable.resolvingSymlinksInPath()
        self.codexHome = codexHome ?? LocalIndex.codexDirectory(home: home)
        self.codexCommand = codexCommand
    }

    public func configFile(_ agent: Agent) -> URL {
        agent == .codex ? codexHome.appendingPathComponent("config.toml")
                        : home.appendingPathComponent(".gemini/config/mcp_config.json")
    }

    private func state(_ entry: Any?, agent: Agent) throws -> MCPRegistrationState {
        guard let entry, !(entry is NSNull) else { return .missing }
        guard let server = entry as? Object, let path = server["command"] as? String,
              path.hasPrefix("/"), server["url"] == nil || server["url"] is NSNull,
              server["serverUrl"] == nil || server["serverUrl"] is NSNull,
              let args = server["args"] as? [String], args.first == "--mcp",
              args.count == 1 || args == ["--mcp", agent.rawValue] else { throw Problem.conflict }
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard url == executable || path.hasSuffix("/Concertino.app/Contents/MacOS/Concertino") else { throw Problem.conflict }
        let enabled = agent == .codex ? server["enabled"] as? Bool != false : server["disabled"] as? Bool != true
        guard enabled else { return .disabled }
        return url == executable ? .ready : .repair
    }

    /// Ask Codex for its effective hooks and approval verdict for each project.
    /// A hash in config.toml alone cannot tell us if the command has changed.
    public func codexHookStatuses(in folders: [String]) -> [String: CodexHookStatus] {
        var statuses = Dictionary(folders.map { ($0, CodexHookStatus.unavailable) }, uniquingKeysWith: { first, _ in first })
        guard !folders.isEmpty, let command = codexCommand ?? CodexAppServer.executable(home: home) else { return statuses }
        do {
            let rpc = try CodexAppServer(command: command, home: home, codexHome: codexHome)
            defer { rpc.close() }
            _ = try rpc.request("initialize", ["clientInfo": ["name": "concertino_settings", "version": "1"],
                                               "capabilities": ["experimentalApi": true]], timeout: 4)
            try rpc.send(["method": "initialized"])
            let response = try rpc.request("hooks/list", ["cwds": folders], timeout: 5)
            let canonicalFolders = Dictionary(folders.map {
                (URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path, $0)
            }, uniquingKeysWith: { first, _ in first })
            for entry in response["data"] as? [Object] ?? [] {
                guard let folder = entry["cwd"] as? String else { continue }
                let target = statuses[folder] != nil ? folder
                    : canonicalFolders[URL(fileURLWithPath: folder).resolvingSymlinksInPath().standardizedFileURL.path]
                guard let target else { continue }
                statuses[target] = codexHookStatus(entry)
            }
        } catch { /* Keep unverified folders unavailable, including on older Codex versions. */ }
        return statuses
    }

    func codexHookStatus(_ entry: [String: Any]) -> CodexHookStatus {
        guard let hooks = entry["hooks"] as? [Object],
              (entry["errors"] as? [Any])?.isEmpty == true,
              (entry["warnings"] as? [Any])?.isEmpty == true else { return .unavailable }
        var result = CodexHookStatus.missing
        for hook in hooks {
            guard hook["eventName"] as? String == "userPromptSubmit", hook["handlerType"] as? String == "command",
                  let command = hook["command"] as? String, matchesHook(command, agent: .codex) else { continue }
            let matcher = hook["matcher"]
            guard let enabled = hook["enabled"] as? Bool, let trust = hook["trustStatus"] as? String,
                  hook["async"] as? Bool == false,
                  matcher == nil || matcher is NSNull || matcher as? String == "" else {
                if result == .missing { result = .unavailable }
                continue
            }
            if !enabled {
                if result == .missing { result = .disabled }
            } else if trust == "trusted" || trust == "managed" {
                return .trusted
            } else if trust == "untrusted" || trust == "modified" {
                result = .needsTrust
            } else if result != .needsTrust {
                result = .unavailable
            }
        }
        return result
    }

    var antigravityHookFile: URL { home.appendingPathComponent(".gemini/config/hooks.json") }

    /// Verify the synchronous prompt handler installed by ConfigureSessionHooks.py.
    /// Neither a project bridge nor a running MCP server proves that this hook exists.
    public func antigravityHookStatus() -> AntigravityHookStatus {
        do {
            let data = try Data(contentsOf: antigravityHookFile)
            guard let document = try JSONSerialization.jsonObject(with: data) as? Object else { return .unavailable }
            guard let entry = document["concertino-linked-sessions"] else { return .missing }
            guard let group = entry as? Object else { return .unavailable }
            guard let invocation = group["PreInvocation"] else { return .missing }
            guard let handlers = invocation as? [Object], handlers.count == 1, let handler = handlers.first,
                  handler["type"] == nil || handler["type"] as? String == "command",
                  handler["async"] as? Bool != true, let command = handler["command"] as? String,
                  matchesHook(command, agent: .antigravity) else { return .unavailable }
            for item in [group, handler] where item["disabled"] as? Bool == true || item["enabled"] as? Bool == false {
                return .disabled
            }
            return .ready
        } catch CocoaError.fileReadNoSuchFile { return .missing }
        catch { return .unavailable }
    }

    /// Accept literal shell paths only. Resolve after unquoting because Darwin may
    /// report the same executable as either /var/... or /private/var/....
    private func matchesHook(_ command: String, agent: Agent) -> Bool {
        let suffix = " --session-hook \(agent.rawValue)"
        guard command.hasSuffix(suffix) else { return false }
        let token = String(command.dropLast(suffix.count))
        let path: String
        if token.hasPrefix("'"), token.hasSuffix("'"), token.count > 1 {
            let escapedQuote = "'\"'\"'"
            path = String(token.dropFirst().dropLast()).replacingOccurrences(of: escapedQuote, with: "'")
            guard "'" + path.replacingOccurrences(of: "'", with: escapedQuote) + "'" == token else { return false }
        } else if token.hasPrefix("\""), token.hasSuffix("\""), token.count > 1 {
            var decoded = ""
            var escaped = false
            for c in token.dropFirst().dropLast() {
                if escaped {
                    guard "\\\"$`".contains(c) else { return false }
                    decoded.append(c)
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else {
                    guard !"\"$`".contains(c) else { return false }
                    decoded.append(c)
                }
            }
            guard !escaped else { return false }
            path = decoded
        } else {
            guard token.range(of: #"^[A-Za-z0-9_@%+=:,./-]+$"#, options: .regularExpression) != nil else { return false }
            path = token
        }
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return false }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path == executable.path
    }

    /// Inspection is read-only. Writing uses the host's existing entry and only updates
    /// its executable, launch arguments and enable flag.
    public func registration(_ agent: Agent, connect: Bool = false) throws -> MCPRegistrationState {
        if connect && (executable.path.hasPrefix("/Volumes/") || executable.path.contains("/AppTranslocation/")) {
            throw Problem.moveApp
        }
        if agent == .codex {
            if !connect { return try readCodexRegistration() }
            do { return try configureCodex() }
            catch where error is SourceError || CodexAppServer.transportFailed(error) { throw Problem.client }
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
        try handle.synchronize()
        try handle.close()
        if original != nil {
            let attrs = try fm.attributesOfItem(atPath: file.path)
            if let mode = attrs[.posixPermissions] { try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: temp.path) }
            guard try Data(contentsOf: file) == original else { throw Problem.changed }
        } else if fm.fileExists(atPath: file.path) { throw Problem.changed }
        guard rename(temp.path, file.path) == 0 else { throw Problem.write }
        return .ready
    }

    // Settings inspects the user's registration file. The live handshake independently
    // tells us which build the host actually loaded, including with layered settings.
    private func readCodexRegistration() throws -> MCPRegistrationState {
        let fd = open(configFile(.codex).path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return .missing }
            throw Problem.invalid
        }
        guard let file = fdopen(fd, "r") else { close(fd); throw Problem.invalid }
        defer { fclose(file) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size <= 4 * 1024 * 1024 else { throw Problem.invalid }
        let document = toml_parse_file(file)
        defer { toml_free(document) }
        guard document.ok else { throw Problem.invalid }
        let servers = toml_get(document.toptab, "mcp_servers")
        if servers.type == TOML_UNKNOWN { return .missing }
        guard servers.type == TOML_TABLE else { throw Problem.invalid }
        let entry = toml_get(servers, "concertino")
        if entry.type == TOML_UNKNOWN { return .missing }
        guard entry.type == TOML_TABLE, toml_get(entry, "url").type == TOML_UNKNOWN,
              toml_get(entry, "serverUrl").type == TOML_UNKNOWN else { throw Problem.conflict }
        func string(_ datum: toml_datum_t) throws -> String {
            guard datum.type == TOML_STRING, let value = datum.u.str.ptr else { throw Problem.invalid }
            // Do not truncate a TOML string containing an embedded NUL into a valid command.
            guard strlen(value) == Int(datum.u.str.len), let decoded = String(validatingUTF8: value) else { throw Problem.invalid }
            return decoded
        }
        let arguments = toml_get(entry, "args")
        guard arguments.type == TOML_ARRAY else { throw Problem.conflict }
        let args = try (0..<Int(arguments.u.arr.size)).map { try string(arguments.u.arr.elem[$0]) }
        let enabled = toml_get(entry, "enabled")
        guard enabled.type == TOML_UNKNOWN || enabled.type == TOML_BOOLEAN else { throw Problem.invalid }
        return try state(["command": try string(toml_get(entry, "command")), "args": args,
                          "enabled": enabled.type == TOML_UNKNOWN || enabled.u.boolean], agent: .codex)
    }

    private func configureCodex() throws -> MCPRegistrationState {
        guard let command = codexCommand ?? CodexAppServer.executable(home: home) else { throw Problem.noCodex }
        try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let rpc = try CodexAppServer(command: command, home: home, codexHome: codexHome)
        defer { rpc.close() }
        _ = try rpc.request("initialize", ["clientInfo": ["name": "concertino_settings", "version": "1"]])
        try rpc.send(["method": "initialized"])
        let snapshot = try rpc.request("config/read", ["includeLayers": true])
        guard let config = snapshot["config"] as? Object else { throw Problem.invalid }
        let servers = config["mcp_servers"] as? Object
        let current = try state(servers?["concertino"], agent: .codex)
        guard current != .ready else { return current }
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

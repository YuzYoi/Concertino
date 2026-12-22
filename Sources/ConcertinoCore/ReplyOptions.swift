import Foundation

/// Display evidence only. An inherited value must never become an explicit
/// override, even when the native client changes settings between turns.
public struct RecordedReplySettings: Hashable, Sendable {
    public let model: String?
    public let title: String?
    public let effort: String?
    public let mode: ReplyOptions.Mode?

    init(model: String? = nil, title: String? = nil, effort: String? = nil, mode: String? = nil) {
        self.model = model.flatMap { ReplyOptions.validID($0) ? $0 : nil }
        self.title = title.flatMap {
            !$0.isEmpty && $0.utf8.count <= 160 && $0.rangeOfCharacter(from: .controlCharacters) == nil ? $0 : nil
        }
        self.effort = effort.flatMap { ReplyOptions.validID($0) ? $0.lowercased() : nil }
        self.mode = mode.flatMap(ReplyOptions.Mode.init(rawValue:))
    }
}

/// Overrides for an explicit original-session reply. Missing fields stay
/// with the native client. These never change approval or execution policies.
public struct ReplyOptions: Equatable, Sendable {
    public enum Mode: String, Codable, Sendable {
        case standard = "default", plan
    }

    public var model: String?
    public var effort: String?
    public var mode: Mode?

    public init(model: String? = nil, effort: String? = nil, mode: Mode? = nil) {
        self.model = model
        self.effort = effort
        self.mode = mode
    }

    static func validID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && !value.hasPrefix("-") &&
            !value.unicodeScalars.contains { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }
    }

    func validate(for session: Session) throws {
        guard model.map(Self.validID) != false, effort.map(Self.validID) != false,
              session.agent == .codex || ((effort == nil || model != nil) &&
                  (mode == nil || (session.isAntigravityCLI && mode == .plan))) else {
            throw SourceError.unavailable("These reply settings are unavailable in this session.")
        }
    }
}

/// Read on demand. Listing choices never resumes a thread or starts a turn.
public struct ReplyCatalog: Sendable {
    public struct Model: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public internal(set) var efforts: [String]
        // Some clients publish only concrete model/effort pairs.
        public let requiredEffort: String?
    }

    public let models: [Model]
    public let modes: [ReplyOptions.Mode]
    public let currentModel: String?
    public let currentEffort: String?
    public internal(set) var currentMode: ReplyOptions.Mode? = nil

    public static func read(for session: Session) throws -> Self {
        let unavailable = SourceError.unavailable("Couldn’t load models from the original client.")
        if session.agent == .codex {
            let home = FileManager.default.homeDirectoryForCurrentUser
            guard let command = CodexAppServer.executable(home: home),
                  let directory = session.replyDirectory(), canonicalRoot(directory) == directory else { throw unavailable }
            let server = try CodexAppServer(command: command, home: URL(fileURLWithPath: directory), codexHome: LocalIndex.codexDirectory())
            defer { server.close() }
            try server.initialize(experimental: true)
            let info = try? server.request("thread/read", ["threadId": session.uuid, "includeTurns": false])
            let thread = info?["thread"] as? CodexAppServer.Object
            let current = thread?["id"] as? String == session.uuid ? thread : nil
            let models = try server.replyModels(provider: current?["modelProvider"] as? String)
            guard !models.isEmpty else { throw unavailable }
            let modes = (try? server.replyModes()) ?? []
            let collaboration = current?["collaborationMode"] as? CodexAppServer.Object
            let settings = RecordedReplySettings(model: current?["model"] as? String,
                effort: current?["reasoningEffort"] as? String,
                mode: collaboration?["mode"] as? String ?? current?["collaborationMode"] as? String)
            return Self(models: models, modes: modes, currentModel: settings.model,
                        currentEffort: settings.effort, currentMode: settings.mode)
        }
        if session.isAntigravityDesktop {
            guard let project = session.projectID else { throw unavailable }
            try DesktopAgentTurn.checkWorker(project: project, needsReplyModel: true)
        }
        guard let command = AntigravityCLI.executable, let cli = AntigravityCLI.physicalPath(command) else { throw unavailable }
        let environment = AntigravityCLI.quotaEnvironment
        // A positional "models" must never reach a client which would
        // interpret it as a prompt. Look for the subcommand first.
        guard let help = AntigravityCLI.readOutput(cli: cli, arguments: ["--help"], timeout: 4, environment: environment),
              help.status == 0, help.text.range(of: #"(?m)^\s*models\s+"#, options: .regularExpression) != nil,
              help.text.range(of: #"(?m)^\s*--model\b"#, options: .regularExpression) != nil,
              let list = AntigravityCLI.readOutput(cli: cli, arguments: ["models"], timeout: 12, environment: environment),
              list.status == 0 else { throw unavailable }
        // Desktop accepts full variant IDs. Older CLI clients that lack
        // --effort can also use those exact IDs, but not a separate flag.
        let separate = session.isAntigravityDesktop ||
            help.text.range(of: #"(?m)^\s*--effort\b"#, options: .regularExpression) != nil
        let models = antigravityModels(list.text, separateEffort: separate)
        guard !models.isEmpty else { throw unavailable }
        let plan = session.isAntigravityCLI &&
            help.text.range(of: #"(?m)^\s*--mode\b[^\n]*\bplan\b"#, options: .regularExpression) != nil
        return Self(models: models, modes: plan ? [.plan] : [], currentModel: nil, currentEffort: nil)
    }

    static let antigravityEfforts = ["none", "low", "medium", "high", "xhigh", "max"]

    static func antigravityModels(_ list: String, separateEffort: Bool = true) -> [Model] {
        var models: [Model] = []
        for row in list.split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let id = String(parts[0])
            guard ReplyOptions.validID(id), id.range(of: #"^[a-z0-9][a-z0-9_.-]*$"#, options: .regularExpression) != nil else { continue }
            var title = String(parts[1].prefix(120)).trimmingCharacters(in: .whitespaces)
            let effort = separateEffort ? antigravityEfforts.first { id.hasSuffix("-" + $0) } : nil
            let base = effort.map { String(id.dropLast($0.count + 1)) } ?? id
            if let effort, title.lowercased().hasSuffix(" (" + effort + ")") {
                title = String(title.dropLast(effort.count + 3))
            }
            if let i = models.firstIndex(where: { $0.id == base }) {
                if let effort, !models[i].efforts.contains(effort) { models[i].efforts.append(effort) }
                if effort == nil {
                    models[i] = Model(id: base, title: title.isEmpty ? base : title, efforts: models[i].efforts, requiredEffort: nil)
                }
            } else {
                models.append(Model(id: base, title: title.isEmpty ? base : title,
                                    efforts: effort.map { [$0] } ?? [], requiredEffort: effort))
            }
        }
        for i in models.indices {
            let offered = models[i].efforts
            models[i].efforts = antigravityEfforts.filter(offered.contains)
        }
        return models
    }
}

extension CodexAppServer {
    func replyModes() throws -> [ReplyOptions.Mode] {
        let rows = try request("collaborationMode/list", [:])["data"] as? [Object] ?? []
        return [ReplyOptions.Mode.standard, .plan].filter { mode in
            rows.contains { $0["mode"] as? String == mode.rawValue }
        }
    }

    /// Use exactly the same catalog for the picker and the pre-send check.
    /// Stop early when checking one model, even on a paginated server.
    func replyModels(provider: String? = nil, until matches: ((Object) -> Bool)? = nil) throws -> [ReplyCatalog.Model] {
        var params: Object = [:], result: [ReplyCatalog.Model] = []
        params["modelProvider"] = provider
        var cursors = Set<String>(), ids = Set<String>()
        let malformed = SourceError.unavailable("Codex returned an unreadable model list.")
        repeat {
            let page = try request("model/list", params)
            guard let rows = page["data"] as? [Object] else { throw malformed }
            for row in rows {
                guard matches?(row) ?? (row["hidden"] as? Bool != true),
                      let id = row["model"] as? String, ReplyOptions.validID(id), ids.insert(id).inserted else { continue }
                let levels = row["supportedReasoningEfforts"] as? [Object] ?? []
                let efforts = levels.compactMap { $0["reasoningEffort"] as? String }.filter(ReplyOptions.validID)
                let title = row["displayName"] as? String ?? ""
                result.append(.init(id: id, title: title.isEmpty ? id : title, efforts: efforts, requiredEffort: nil))
                if matches != nil { return result }
            }
            guard let next = page["nextCursor"] as? String, !next.isEmpty else { break }
            guard cursors.insert(next).inserted, cursors.count <= 32 else { throw malformed }
            params["cursor"] = next
        } while true
        return result
    }
}

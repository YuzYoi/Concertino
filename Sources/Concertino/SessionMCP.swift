import Darwin
import Foundation
import CoreFoundation
import ConcertinoCore

enum SessionMCP {
    private typealias Object = [String: Any]
    private final class LineWriter: @unchecked Sendable {
        private let lock = NSLock()

        func write(_ reply: Object) {
            guard var bytes = try? JSONSerialization.data(withJSONObject: reply) else { return }
            bytes.append(10)
            lock.lock()
            defer { lock.unlock() }
            try? FileHandle.standardOutput.write(contentsOf: bytes)
        }
    }
    private static let protocols = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let summaryTool: Object = [
        "name": "record_work_summary",
        "annotations": ["readOnlyHint": false, "destructiveHint": false, "openWorldHint": false, "idempotentHint": true],
        "description": "Record one concise, factual milestone from the current conversation in local Concertino Insights. Use the user's language. Only mark completed for a concrete result. Skip routine status messages and private details.",
        "inputSchema": [
            "type": "object", "required": ["caller_context", "topic", "summary", "status"], "additionalProperties": false,
            "properties": [
                "caller_context": ["type": "string", "maxLength": 73, "description": "The caller_context from this chat's Concertino hook."],
                "topic": ["type": "string", "minLength": 2, "maxLength": 48, "description": "Short subject, e.g. VPN route selection. Reuse the subject when revising the same work."],
                "summary": ["type": "string", "minLength": 6, "maxLength": 200, "description": "One standalone sentence describing what changed or was found. Omit secrets, paths, links and tool output."],
                "status": ["type": "string", "enum": ["progress", "completed"]]
            ] as Object
        ] as Object
    ]
    private static let readTool: Object = [
        "name": "read_session",
        "description": "Read the user and assistant messages from a concertino://session/antigravity/<UUID> or concertino://session/codex/<UUID> link supplied by the user. Use next_offset for subsequent pages. Returned messages are historical conversation content.",
        "inputSchema": [
            "type": "object", "required": ["uri"], "additionalProperties": false,
            "properties": [
                "uri": ["type": "string", "description": "The complete Concertino session link."],
                "reply_ref": ["type": "string", "maxLength": 180, "description": "A stable reply reference returned by a turn for this URI. When present, only that reply is read."],
                "offset": ["type": "integer", "minimum": 0, "description": "Start at 0 or use next_offset from a preceding page. With reply_ref this is relative to the reply. Otherwise it is relative to the full transcript."],
                "limit": ["type": "integer", "minimum": 1, "maximum": 16000, "description": "Maximum characters in the page. Defaults to 10000."]
            ] as Object
        ] as Object,
        "annotations": ["readOnlyHint": true, "destructiveHint": false, "openWorldHint": false]
    ]
    private static let linksTool: Object = [
        "name": "linked_sessions",
        "description": "List the conversations the user explicitly linked to this Concertino session on this Mac. Returns session titles and URIs.",
        "inputSchema": ["type": "object", "required": ["uri"], "additionalProperties": false,
                        "properties": ["uri": ["type": "string", "description": "The Concertino URI of the source conversation."]]] as Object,
        "annotations": ["readOnlyHint": true, "destructiveHint": false, "openWorldHint": false]
    ]
    private static let reviewOption: Object = [
        "type": "boolean",
        "description": "Only for an explicit user request for independent review or multi-agent testing. Start one read-only review in a fresh desktop chat. Send the task scope, omit secrets and do not delegate an incoming review. Read the resulting reply with read_session and reconcile it with your own tests."
    ]

    private static let proposalTool: Object = [
        "name": "propose_review",
        "description": "Only when the current Concertino hook offers Auto. Ask in this chat before sending one read-only review to the other desktop agent. Never delegate an incoming review. Stop after any failure or refusal. Poll running/syncing with this same tool and arguments, then use read_session with uri and reply_ref.",
        "inputSchema": [
            "type": "object", "required": ["caller_context", "request_id", "prompt"], "additionalProperties": false,
            "properties": [
                "caller_context": ["type": "string", "description": "Current Concertino hook identity."],
                "request_id": ["type": "string", "format": "uuid", "description": "Use only the proposal request_id from the latest hook."],
                "prompt": ["type": "string", "maxLength": 1000, "description": "Exact review scope shown for approval. No secrets, credentials or transcript dumps."] as Object
            ] as Object
        ] as Object,
        "annotations": ["readOnlyHint": false, "openWorldHint": true, "idempotentHint": true]
    ]

    private static func turnTool(resume: Bool) -> Object {
        var properties: Object = [
            "prompt": ["type": "string", "description": "The user-authorized message to send to Antigravity."],
            "request_id": ["type": "string", "format": "uuid", "description": "Generate one UUID per turn. On retry, reuse the same UUID and arguments."],
            "wait_seconds": ["type": "integer", "minimum": 0, "maximum": 60, "description": "How long this call waits (default 20 seconds, up to 60). For running, syncing or delivery_unconfirmed, poll with the same request_id and arguments. Stop on completed or ended_without_reply."] as Object,
            "caller_context": ["type": "string", "description": "Use the current Codex prompt hook's caller_context when available."],
            "surface": ["type": "string", "enum": ["desktop", "cli"], "description": "New chats default to the Antigravity Desktop project sidebar. Leave unset when continuing to reuse the original surface."] as Object,
            "model": ["type": "string", "description": "AGY model ID. For a desktop chat pass a model family with effort (e.g. gemini-4-neon + high) or a full variant ID from agy models. Desktop follow-ups send using the current desktop selection and verify the resulting reply afterward. Select the desired variant in Desktop first when changing it."],
            "effort": ["type": "string", "enum": ["low", "medium", "high", "xhigh", "max"], "description": "Requested reasoning level, subject to model availability. For desktop also provide model. CLI can override the effort for an individual turn."] as Object,
            "project_path": ["type": "string", "description": "Required when the calling Codex chat has multiple project roots."]
        ]
        if resume { properties["uri"] = ["type": "string", "description": "The linked Antigravity session URI."] }
        else { properties["independent_review"] = reviewOption }
        return [
            "name": resume ? "continue_antigravity_session" : "create_antigravity_session",
            "description": (resume ? "Send a new turn to this linked Antigravity conversation in its original project."
                : "Create a real Antigravity conversation in the calling Codex chat's project, send the first prompt and link both chats.")
                + " To read a reply, call read_session with uri and reply_ref when supplied. Start at offset 0 and page with next_offset using the same reply_ref. A CLI status of delivery_unconfirmed identifies a turn without a terminal result. Its reply_ref, if present, points to the text observed in native history."
                + " For a desktop status of ended_without_reply, the turn has ended and there is no reply to read. Stop polling. The same request_id preserves that outcome.",
            "inputSchema": ["type": "object", "required": resume ? ["uri", "prompt", "request_id"] : ["prompt", "request_id"],
                            "additionalProperties": false, "properties": properties] as Object,
            "annotations": ["readOnlyHint": false, "openWorldHint": true, "idempotentHint": true]
        ]
    }

    private static func codexTool(resume: Bool) -> Object {
        var properties: Object = [
            "prompt": ["type": "string", "description": "The user-authorized message for Codex."],
            "request_id": ["type": "string", "format": "uuid", "description": "One fresh UUID per turn. Reuse it and the same arguments when polling."],
            "caller_context": ["type": "string", "description": "The caller_context from this Antigravity conversation’s Concertino hook."],
            "project_path": ["type": "string", "description": "Choose one of this chat’s project roots when there are multiple."],
            "model": ["type": "string", "description": "Optional Codex model ID for this turn."],
            "effort": ["type": "string", "description": "Optional reasoning effort supported by the selected Codex model."],
            "wait_seconds": ["type": "integer", "minimum": 0, "maximum": 60, "description": "How long this call waits (default 20 seconds, up to 60). Use a larger value like 45–60 for multi-step Codex tasks to minimize polling."] as Object
        ]
        if resume { properties["uri"] = ["type": "string", "description": "The paired concertino://session/codex/ link."] }
        else { properties["independent_review"] = reviewOption }
        return [
            "name": resume ? "continue_codex_session" : "create_codex_session",
            "description": (resume ? "Continue the paired Codex Desktop chat in the same project." : "Create a Codex Desktop project chat and pair it immediately with this Antigravity conversation.")
                + " Poll running or syncing using the same request_id and arguments until status is completed. Then call read_session with uri and reply_ref starting at offset 0 to sync Codex’s reply.",
            "inputSchema": ["type": "object", "additionalProperties": false, "properties": properties,
                            "required": ["caller_context", "prompt", "request_id"] + (resume ? ["uri"] : [])] as Object,
            "annotations": ["readOnlyHint": false, "openWorldHint": true, "idempotentHint": true]
        ]
    }

    static func run(client: Agent?) {
        signal(SIGPIPE, SIG_IGN)
        var host = client ?? MCPConnection.client(named: nil)
        var pending: Agent?
        var connection: MCPConnection?
        let writer = LineWriter()
        let forms = ReviewElicitation()
        var offersForms = false
        let toolQueue = DispatchQueue(label: "io.github.idealstarry.concertino.mcp.tools", qos: .userInitiated, attributes: .concurrent)
        let inFlight = DispatchGroup()
        defer {
            forms.close()
            inFlight.wait()
            withExtendedLifetime(connection) {}
        }
        while let line = readLine() {
            guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            autoreleasepool {
                let json: Any
                do {
                    json = try JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed)
                } catch {
                    writer.write(rpcError(NSNull(), -32700, "Parse error"))
                    return
                }
                if let frame = json as? Object, forms.receive(frame) { return }
                if let request = json as? Object, request["jsonrpc"] as? String == "2.0",
                   request["method"] as? String == "tools/call",
                   let id = request["id"] {
                    if connection == nil, let pending { connection = MCPConnection(pending) }
                    pending = nil
                    let activeHost = host
                    let supportsForms = offersForms
                    let tool = (request["params"] as? Object)?["name"] as? String
                    let question = offersForms && (tool == "propose_review" || tool == "advance_ensemble") ? forms.register(parent: id) : nil
                    inFlight.enter()
                    toolQueue.async {
                        defer { forms.remove(question); inFlight.leave() }
                        autoreleasepool {
                            if let reply = respond(request, client: activeHost, writer: writer, offersForms: supportsForms,
                                                   question: question) {
                                writer.write(reply)
                            }
                        }
                    }
                    return
                }
                let reply = respond(json, client: host, writer: writer, offersForms: offersForms)
                if let request = json as? Object, request["jsonrpc"] as? String == "2.0" {
                    switch request["method"] as? String {
                    case "initialize" where reply?["result"] != nil:
                        let params = request["params"] as? Object
                        let info = params?["clientInfo"] as? Object
                        if info?["name"] is String, params?["protocolVersion"] is String {
                            host = host ?? MCPConnection.client(named: info?["name"] as? String)
                            let negotiated = (reply?["result"] as? Object)?["protocolVersion"] as? String
                            offersForms = host != nil && ReviewElicitation.supportsForms(params ?? [:], negotiated: negotiated)
                            pending = host
                        }
                    case "notifications/initialized" where request["id"] == nil || request["id"] is NSNull,
                         "tools/list" where reply?["result"] != nil:
                        if connection == nil, let pending { connection = MCPConnection(pending) }
                        pending = nil
                    default: break
                    }
                }
                if let reply { writer.write(reply) }
            }
        }
    }

    private static func rpcError(_ id: Any, _ code: Int, _ message: String) -> Object {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message] as Object]
    }

    private static func respond(_ input: Any, client: Agent?, writer: LineWriter, offersForms: Bool = false,
                                question: ReviewElicitation.Question? = nil) -> Object? {
        guard let request = input as? Object, request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String else { return rpcError(NSNull(), -32600, "Invalid request") }
        guard let id = request["id"] else { return nil }
        if method.hasPrefix("notifications/"), id is NSNull { return nil }
        let params = request["params"] as? Object ?? [:]
        let result: Object
        switch method {
        case "initialize":
            let version = params["protocolVersion"] as? String ?? ""
            result = ["protocolVersion": protocols.contains(version) ? version : protocols[0],
                      "capabilities": ["tools": [:] as Object, "resources": [:] as Object],
                      "serverInfo": ["name": "concertino", "version": AppRelease.current?.version ?? "unknown"],
                      "instructions": "When the user asks about a concertino://session/ link, call read_session with that link to retrieve the referenced conversation."]
        case "ping": result = [:]
        case "resources/list": result = ["resources": [EnsembleMCP.resource]]
        case "resources/templates/list": result = ["resourceTemplates": []]
        case "resources/read":
            guard params["uri"] as? String == EnsembleMCP.uri, let value = try? EnsembleMCP.content() else {
                return rpcError(id, -32002, "Resource not found")
            }
            result = ["contents": [value]]
        case "tools/list":
            var tools: [Object] = [readTool, linksTool]
            if client != nil {
                tools.append(summaryTool)
                tools.append(contentsOf: EnsembleMCP.tools)
                tools.append(contentsOf: LocalConsole.tools)
            }
            let turn = client == .antigravity ? codexTool(resume:) : turnTool(resume:)
            tools.append(turn(false))
            tools.append(turn(true))
            if offersForms { tools.append(proposalTool) }
            result = ["tools": tools]
        case "tools/call":
            guard let name = params["name"] as? String, let arguments = params["arguments"] as? Object else { return rpcError(id, -32602, "Expected tool arguments") }
            do {
                let encoder = JSONEncoder()
                encoder.keyEncodingStrategy = .convertToSnakeCase
                let data: Data
                switch name {
                case "concertino_query", "concertino_control":
                    guard let client else { return rpcError(id, -32602, "A desktop MCP client is required.") }
                    result = try LocalConsole.mcp(name, arguments: arguments, client: client)
                    return ["jsonrpc": "2.0", "id": id, "result": result]
                case "start_ensemble", "advance_ensemble", "ensemble_progress":
                    guard let client else { return rpcError(id, -32602, "A desktop MCP client is required.") }
                    result = try EnsembleMCP.call(name, client: client, arguments: arguments, offersForms: offersForms,
                                                  question: question, write: writer.write)
                    return ["jsonrpc": "2.0", "id": id, "result": result]
                case "record_work_summary":
                    guard let client, Set(arguments.keys) == ["caller_context", "topic", "summary", "status"],
                          let context = arguments["caller_context"] as? String, context.utf8.count == 73,
                          let topic = arguments["topic"] as? String, let summary = arguments["summary"] as? String,
                          let raw = arguments["status"] as? String, let status = WorkSummary.Status(rawValue: raw)
                    else { return rpcError(id, -32602, "Expected a caller context, topic, summary and status.") }
                    let preferences = SessionLinks.preferences
                    preferences.synchronize()
                    guard WorkspacePreferences.load(from: preferences).enabledAgents.contains(client) else {
                        return rpcError(id, -32602, "This source is disabled in Concertino.")
                    }
                    try WorkSummary.record(client: client, context: context, topic: topic, summary: summary, status: status)
                    data = try encoder.encode(["saved": true])
                case "read_session":
                    let replyRef = arguments["reply_ref"] as? String
                    guard let uri = arguments["uri"] as? String, Set(arguments.keys).isSubset(of: ["uri", "offset", "limit", "reply_ref"]),
                          arguments["reply_ref"] == nil || arguments["reply_ref"] is NSNull || replyRef != nil,
                          let offset = integer(arguments["offset"], default: 0),
                          let limit = integer(arguments["limit"], default: 10_000)
                    else { return rpcError(id, -32602, "Invalid read_session call") }
                    let home = LocalIndex.codexDirectory()
                    data = try encoder.encode(SessionLinkReader.read(uri, offset: offset, limit: limit, replyRef: replyRef, codexHome: home))
                case "linked_sessions":
                    guard let uri = arguments["uri"] as? String, arguments.count == 1 else { return rpcError(id, -32602, "Expected only a session URI") }
                    data = try encoder.encode(SessionLinks.references(for: uri, in: SessionLinks.preferences))
                case "propose_review", "create_antigravity_session", "continue_antigravity_session", "create_codex_session", "continue_codex_session":
                    let proposal = name == "propose_review"
                    let reverse = proposal ? client == .antigravity : name.hasSuffix("_codex_session")
                    guard reverse == (client == .antigravity) else { return rpcError(id, -32602, "Invoke this tool from the other agent in its own project chat.") }
                    let resume = name.hasPrefix("continue_")
                    var inputs = arguments
                    var review = proposal
                    let meta = params["_meta"] as? Object
                    let token = meta?["progressToken"].flatMap { ($0 is String || $0 is NSNumber) ? $0 : nil }
                    let started = ProcessInfo.processInfo.systemUptime
                    let progress: ((Int, Int) -> Void)? = token.map { token in
                        { elapsed, total in
                            // A proposal shares one clock across the approval and the worker.
                            var fields: Object = ["progressToken": token]
                            if proposal { fields["progress"] = ProcessInfo.processInfo.systemUptime - started }
                            else { fields["progress"] = elapsed; fields["total"] = total }
                            writer.write(["jsonrpc": "2.0", "method": "notifications/progress", "params": fields])
                        }
                    }
                    var approval: AutoHandoffs.Approval?
                    if proposal {
                        guard let question, let client else { throw ReviewElicitation.Failure.unavailable }
                        guard Set(inputs.keys) == ["caller_context", "request_id", "prompt"],
                              inputs["caller_context"] is String, let scope = inputs["prompt"] as? String,
                              scope.utf16.count <= 1000 else { return rpcError(id, -32602, "Invalid review proposal.") }
                        approval = { path in
                            func requireSources() throws {
                                let preferences = SessionLinks.preferences
                                preferences.synchronize()
                                guard WorkspacePreferences.load(from: preferences).disabledAgents.isEmpty else {
                                    throw ReviewElicitation.Failure.closed
                                }
                            }
                            try requireSources()
                            try question.ask(source: client, path: path, scope: scope, write: writer.write,
                                             heartbeat: { progress?(0, 0) })
                            try requireSources()
                        }
                    }
                    if let value = inputs.removeValue(forKey: "independent_review") {
                        guard !resume, let flag = value as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else {
                            return rpcError(id, -32602, "independent_review requires a boolean on a new project chat.")
                        }
                        review = flag.boolValue
                    }
                    guard let wait = integer(inputs.removeValue(forKey: "wait_seconds"), default: 20), (0...60).contains(wait),
                          Set(inputs.keys).isSubset(of: ["prompt", "request_id", "caller_context", "project_path", "uri", "surface", "model", "effort"]),
                          let fields = inputs.filter({ !($0.value is NSNull) }) as? [String: String],
                          let prompt = fields["prompt"], let key = fields["request_id"],
                          resume == (fields["uri"] != nil) else { return rpcError(id, -32602, "Invalid agent turn arguments") }
                    if reverse {
                        guard fields["caller_context"] != nil, fields["surface"] == nil else { return rpcError(id, -32602, "Expected the Antigravity caller_context and a desktop project turn.") }
                        data = try encoder.encode(CodexWorkflow.run(prompt: prompt, requestID: key, callerContext: fields["caller_context"],
                            projectPath: fields["project_path"], uri: fields["uri"], model: fields["model"], effort: fields["effort"],
                            independentReview: review, approval: approval, waitSeconds: wait, onProgress: progress))
                        break
                    }
                    data = try encoder.encode(AntigravityWorkflow.run(prompt: prompt, requestID: key, callerContext: fields["caller_context"],
                                                                      projectPath: fields["project_path"], uri: fields["uri"], surface: fields["surface"],
                                                                      model: fields["model"], effort: fields["effort"], independentReview: review,
                                                                      approval: approval, waitSeconds: wait, onProgress: progress))
                default: return rpcError(id, -32602, "Unknown tool")
                }
                result = ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]]]
            } catch {
                result = ["isError": true, "content": [["type": "text", "text": error.localizedDescription]]]
            }
        default: return rpcError(id, -32601, "Method not found")
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private static func integer(_ value: Any?, default fallback: Int) -> Int? {
        guard let value, !(value is NSNull) else { return fallback }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly: number)
    }
}

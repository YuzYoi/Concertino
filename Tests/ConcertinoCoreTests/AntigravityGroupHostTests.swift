import Foundation
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import ConcertinoCore
#endif

enum AntigravityGroupHostChecks {
    private typealias Object = [String: Any]
    private struct Failure: Error { let reason: String }

    private static let schema = Data(#"""
        {"type":"object","required":["reply","assignments"],"additionalProperties":false,"properties":{
          "reply":{"type":"string"},"assignments":{"type":"array","items":{"type":"object","additionalProperties":false,
          "required":["member","task"],"properties":{"member":{"type":"integer"},"task":{"type":"string"}}}}}}
        """#.utf8)
    private static let prompt = "Fixture text\n/not-a-command"
    private static let help = """
      help
      login
      models
      --no-server
      --settings
      --model
      --effort
      --input-format stream-json
      --output-format stream-json
      --json-schema
      --disable-slash-commands
      --print-timeout
      --log-file
      """

    private static func replies() throws {
        typealias Plan = GroupArrangement
        guard var contract = try JSONSerialization.jsonObject(with: schema) as? Object,
              var fields = contract["properties"] as? Object else { throw Failure(reason: "schema fixture") }
        fields["calls"] = ["type": "array", "items": ["type": "object", "additionalProperties": false,
            "properties": ["action": ["type": "string"], "arguments": ["type": "string"]], "required": ["action", "arguments"]]]
        contract["properties"] = fields
        contract["required"] = ["reply", "assignments", "calls"]
        let previous = try JSONSerialization.data(withJSONObject: contract, options: .sortedKeys)
        fields["assignments"] = ["type": "array", "items": ["type": "object", "additionalProperties": false,
            "properties": ["member": ["type": "integer"], "task": ["type": "string"],
                           "after": ["type": "array", "items": ["type": "integer"]]],
            "required": ["member", "task", "after"]]]
        contract["properties"] = fields
        let encoded = try JSONSerialization.data(withJSONObject: contract, options: .sortedKeys)
        let duplicate = String(decoding: encoded, as: UTF8.self).replacingOccurrences(of: #""type":"array""#,
                                                                                   with: #""type":"array","type":"array""#)
        guard encoded == Plan.hostSchema, previous == Plan.serialHostSchema, Plan.checkedHostSchema(previous) == previous,
              Plan.checkedHostSchema(Data(duplicate.utf8)) == nil
        else { throw Failure(reason: "schema fields") }
        func parse(_ text: String) -> Plan.HostAnswer? { Plan.hostAnswer(text, memberCount: 2) }
        func request(_ args: String, count: Int = 1) throws -> String {
            let calls = Array(repeating: Plan.HostCall(action: "activity", arguments: args), count: count)
            let json = String(decoding: try JSONEncoder().encode(calls), as: UTF8.self)
            return #"{"calls":\#(json),"reply":"","assignments":[]}"#
        }
        let args = #"{"offset":0,"limit":12,"query":"a,b:\"x\""}"#
        let boundary = #"{"q":""# + String(repeating: "x", count: 4088) + #""}"#
        let old = #"{"reply":"Done","assignments":[{"task":"Check","member":2}]}"#
        let current = #"{"reply":"Done","calls":[],"assignments":[{"task":"Check","member":2}]}"#
        guard try JSONDecoder().decode(Plan.HostAnswer.self, from: Data(old.utf8)).calls.isEmpty,
              let prior = parse(old), prior.calls.isEmpty, prior.assignments == [.init(member: 1, task: "Check")],
              parse(current)?.assignments == prior.assignments,
              try parse(request(args, count: 4))?.calls == Array(repeating: .init(action: "activity", arguments: args), count: 4),
              try parse(request(args, count: 5)) == nil, boundary.utf8.count == 4096,
              try parse(request(boundary))?.calls.first?.arguments == boundary,
              try parse(request(boundary + " ")) == nil else { throw Failure(reason: "host reply bounds") }
        for bad in ["", "[]", "null", #"{"q":{} }"#, #"{"q":[]}"#, #"{"q":1,}"#,
                    #"{"q":"a","q":"b"}"#, #"{"q":"a","\u0071":"b"}"#,
                    #"{"q":true}"#, #"{"q":null}"#, #"{"q":1.0}"#, #"{"q":1e0}"#, #"{"q":9223372036854775808}"#] {
            if try parse(request(bad)) != nil { throw Failure(reason: "accepted arguments " + bad) }
        }
        for bad in [
            #"{"reply":"","assignments":[],"calls":[]}"#, #"{"reply":"ok","assignments":[],"calls":null}"#,
            #"{"reply":"ok","assignments":[],"calls":[],"calls":[]}"#, #"{"reply":"ok","assignments":[],"extra":1}"#,
            #"{"reply":"ok","assignments":[{"member":2,"task":"A"},{"member":2,"task":"B"}]}"#,
            #"{"reply":"ok","assignments":[],"calls":[{"action":"","arguments":"{}"}]}"#,
            #"{"reply":"ok","assignments":[],"calls":[{"action":"a","arguments":{}}]}"#,
            #"{"reply":"ok","assignments":[],"calls":[{"action":"a","arguments":"{}","extra":1}]}"#,
            #"{"reply":"ok","assignments":[],"calls":[{"action":"a","action":"b","arguments":"{}"}]}"#
        ] where parse(bad) != nil { throw Failure(reason: "accepted " + bad) }
    }

    private static func continuations(_ executable: URL) throws {
        let contract = try JSONSerialization.jsonObject(with: GroupArrangement.hostSchema)
        for (mode, inputs, checks) in [
            ("direct", 1, 0), ("once", 2, 1), ("twice", 3, 2), ("end", 2, 1), ("limit", 3, 2),
            ("denied", 1, 1), ("blank", 1, 1), ("large", 1, 1), ("cancel", 1, 1), ("stopped", 1, 0),
            ("bad-call", 1, 0), ("eof-call", 1, 0), ("repeat", 2, 1), ("gap", 2, 1), ("foreign", 2, 1),
            ("schema", 2, 1), ("tool", 2, 1), ("restart", 2, 1), ("diagnostic", 2, 1), ("truncated", 2, 1)
        ] {
            let ok = ["direct", "once", "twice", "end"].contains(mode)
            let progress = Progress(totalUnitCount: 1)
            var launches = 0, prompts = 0, sent = 0, lookups = 0, closes = 0
            let mock: AntigravityGroupHost.Runner = { command, receive in
                let args = command.arguments
                if args == ["--help"] { _ = try receive(Data(help.utf8)); return }
                if args == ["--no-server", "help", "login"] { _ = try receive(Data("--status".utf8)); return }
                if args == ["--no-server", "login", "--status"] { return }
                launches += 1
                guard command.multiTurn, !args.contains("--continue"), !args.contains("--conversation"),
                      !args.contains("-p") else { throw Failure(reason: "unexpected continuation options") }
                let id = UUID().uuidString
                func emit(_ event: Object) throws {
                    guard let message = try receive(JSONSerialization.data(withJSONObject: event)) else { return }
                    if message.isEmpty { closes += 1; return }
                    guard message.last == 10, let user = try JSONSerialization.jsonObject(with: message) as? Object,
                          user["event"] as? String == "user",
                          (user["message"] as? Object)?["content"] as? String == (sent == 0 ? prompt : "approved \(sent)"),
                          sent == lookups, closes == 0 else { throw Failure(reason: "unauthorized input " + mode) }
                    sent += 1
                }
                let info: Object = ["cwd": command.workspace.path, "model": "sample-low",
                                    "permission_mode": "strict", "json_schema": contract]
                let header: Object = ["event": "init", "conversation_id": id, "init": info]
                try emit(header)
                for turn in 1...3 {
                    if turn == 2 {
                        if mode == "truncated" { return }
                        if mode == "restart" { try emit(header) }
                        if mode == "diagnostic" { _ = try receive(Data("Error: startup failed".utf8)) }
                        if mode == "tool" { try emit(["event": "step_update", "step_update": ["conversation_id": id, "step_type": "tool"]]) }
                    }
                    let final = mode == "direct" || (turn == 2 && mode != "twice" && mode != "limit") || (turn == 3 && mode == "twice")
                    let call = ["action": "activity", "arguments": mode == "bad-call" ? "[]" : #"{"offset":\#(turn)}"#]
                    let output: Object = ["reply": final ? "Ready" : "", "assignments": [], "calls": final ? [] : [call]]
                    let result: Object = ["conversation_id": turn == 2 && mode == "foreign" ? UUID().uuidString : id,
                                          "num_turns": turn == 2 && mode == "repeat" ? 1 : turn == 2 && mode == "gap" ? 3 : turn,
                                          "json_schema": turn == 2 && mode == "schema" ? [:] : contract,
                                          "status": "SUCCESS", "structured_output": output]
                    let event: Object = ["event": "result", "result": result]
                    if mode == "stopped" { progress.cancel() }
                    if mode == "eof-call" || (final && mode == "end") {
                        try AntigravityGroupHost.finishOutput(JSONSerialization.data(withJSONObject: event), awaitingInput: false,
                                                             multiTurn: true, receive: receive)
                        return
                    }
                    try emit(event)
                    if final { return }
                }
            }
            do {
                let answer = try AntigravityGroupHost.withClient(executable: executable, cancellation: progress, run: mock) { client in
                    try client.reply(prompt: { prompts += 1; return prompt }, model: "sample", effort: "low",
                                     schema: GroupArrangement.hostSchema, lookup: { json in
                        lookups += 1
                        let call = GroupArrangement.HostCall(action: "activity", arguments: #"{"offset":\#(lookups)}"#)
                        guard sent == lookups, GroupArrangement.hostAnswer(json, memberCount: 0)?.calls == [call]
                        else { throw Failure(reason: "wrong lookup " + mode) }
                        if mode == "cancel" { progress.cancel() }
                        if mode == "denied" { return nil }
                        if mode == "blank" { return " " }
                        if mode == "large" { return String(repeating: "x", count: 64_001) }
                        return "approved \(lookups)"
                    })
                }
                guard ok, GroupArrangement.hostAnswer(answer, memberCount: 0)?.reply == "Ready",
                      closes == (mode == "end" ? 0 : 1) else { throw Failure(reason: "accepted continuation " + mode) }
            } catch is CancellationError where progress.isCancelled {}
            catch is SourceError where !ok && !progress.isCancelled {}
            guard launches == 1, prompts == 1, sent == inputs, lookups == checks else { throw Failure(reason: "repeated input " + mode) }
        }
    }

    private static func earlyStart(_ executable: URL) throws {
        let fm = FileManager.default
        let schema = GroupArrangement.hostSchema
        let contract = try JSONSerialization.jsonObject(with: schema)
        let opened = ["login", "start"]
        let waiting = opened + ["wait"]
        let admitted = waiting + ["post", "login"]
        for (mode, expected) in [
            ("signed-out", ["login"]), ("launch-error", opened), ("silent-start", opened), ("bad-init", opened),
            ("cancel", waiting), ("cancel-return", waiting), ("changed-binary", waiting + ["post"]),
            ("login-lost", admitted), ("workspace-gone", admitted), ("cancel-login", admitted),
            ("sent", admitted + ["prepare", "send", "close"])
        ] {
            var events: [String] = []
            var root: URL?
            var probe: URL?
            let progress = Progress(totalUnitCount: 1)
            let mock: AntigravityGroupHost.Runner = { command, receive in
                if events.contains("post") {
                    guard command.root != root, probe == nil || probe == command.root,
                          !command.multiTurn else { throw Failure(reason: "status probe reused a live client") }
                    probe = command.root
                } else {
                    guard root == nil || root == command.root else { throw Failure(reason: "unexpected restart") }
                    root = command.root
                }
                guard !command.arguments.joined().contains(prompt),
                      !command.environment.values.joined().contains(prompt) else {
                    throw Failure(reason: "unexpected restart or draft in launch")
                }
                let args = command.arguments
                if args == ["--help"] { _ = try receive(Data(help.utf8)); return }
                if args == ["--no-server", "help", "login"] { _ = try receive(Data("--status".utf8)); return }
                if args == ["--no-server", "login", "--status"] {
                    events.append("login")
                    if mode == "signed-out" || (mode == "login-lost" && events.contains("post")) {
                        throw AntigravityGroupHost.LoginCheckFailed()
                    }
                    if events.contains("post") {
                        if mode == "workspace-gone", let root { try fm.removeItem(at: root.appendingPathComponent("work")) }
                        if mode == "cancel-login" { progress.cancel() }
                    }
                    return
                }
                events.append("start")
                guard command.multiTurn else { throw Failure(reason: "unexpected early command") }
                if mode == "silent-start" {
                    try AntigravityGroupHost.checkDeadline(now: 16, start: 0, deadline: 85, awaitingInit: true, receivedBytes: 0)
                    throw Failure(reason: "continued silent early start")
                }
                if mode == "launch-error" {
                    _ = try receive(Data("Error: startup failed".utf8))
                    throw Failure(reason: "continued failed early start")
                }
                let id = UUID().uuidString
                let info: Object = ["cwd": command.workspace.path, "model": "sample-low", "json_schema": contract,
                                    "permission_mode": mode == "bad-init" ? "default" : "strict"]
                let header: Object = ["event": "init", "conversation_id": id, "init": info]
                guard let message = try receive(JSONSerialization.data(withJSONObject: header)),
                      let user = try JSONSerialization.jsonObject(with: message) as? Object,
                      user["event"] as? String == "user", (user["message"] as? Object)?["content"] as? String == prompt
                else { throw Failure(reason: "wrong early input") }
                events.append("send")
                let output: Object = ["reply": "Ready", "assignments": [], "calls": []]
                let result: Object = ["conversation_id": id, "status": "SUCCESS", "num_turns": 1,
                                      "json_schema": contract, "structured_output": output]
                let frame: Object = ["event": "result", "result": result]
                guard try receive(JSONSerialization.data(withJSONObject: frame)) == Data()
                else { throw Failure(reason: "early client left open") }
                events.append("close")
            }
            do {
                let output = try AntigravityGroupHost.withClient(executable: executable, cancellation: progress, run: mock) { client in
                    try client.reply(prompt: {
                        events.append("prepare")
                        guard AntigravityGroupHost.inputDeadline != nil else { throw Failure(reason: "missing early input cutoff") }
                        return prompt
                    }, model: "sample", effort: "low", schema: schema, waitForPost: {
                        events.append("wait")
                        guard AntigravityGroupHost.inputDeadline == nil else { throw Failure(reason: "input exposed before admission") }
                        if mode == "cancel" { progress.cancel(); throw CancellationError() }
                        if mode == "cancel-return" { progress.cancel(); return }
                        if mode == "changed-binary" { try Data("replacement".utf8).write(to: executable, options: .atomic) }
                        events.append("post")
                    }, lookup: { _ in throw Failure(reason: "unexpected lookup") })
                }
                guard mode == "sent", GroupArrangement.hostAnswer(output, memberCount: 0)?.reply == "Ready"
                else { throw Failure(reason: "unexpected early answer " + mode) }
            } catch is CancellationError where progress.isCancelled {
            } catch is AntigravityGroupHost.LoginCheckFailed where mode == "signed-out" || mode == "login-lost" {
            } catch is SourceError where ["launch-error", "silent-start", "bad-init", "changed-binary", "workspace-gone"].contains(mode) {}
            guard events == expected, AntigravityGroupHost.inputDeadline == nil, let root, !fm.fileExists(atPath: root.path),
                  probe.map({ !fm.fileExists(atPath: $0.path) }) ?? true
            else { throw Failure(reason: "early admission " + mode + " " + events.joined(separator: ",")) }
        }
    }

    static func run() throws {
        try replies()
        let fm = FileManager.default
        let executable = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("fixture".utf8).write(to: executable, options: .withoutOverwriting)
        defer { try? fm.removeItem(at: executable) }
        try continuations(executable)
        try earlyStart(executable)
        var directories: Set<String> = []
        let modern = ["lookup", "final", "legacy-init", "legacy-result", "missing-calls", "mixed", "bad-arguments",
                      "missing-after", "invalid-after", "graph-chat", "graph", "decimal-after"]
        for mode in modern + ["serial-plan", "serial-graph", "ok", "chat", "old", "no-status", "signed-out", "no-effort", "unknown-model", "bad-effort", "schema",
                     "changed-client", "withdrawn", "invalid-slug",
                     "unconfirmed", "cwd", "wrong-model", "permissions", "wrong-schema", "agent", "duplicate",
                     "tool", "subagent", "foreign", "denied", "incomplete", "resumed", "result-schema",
                     "extra", "zero", "boolean", "fraction", "empty", "duplicate-member", "decimal", "unexpected-calls",
                     "startup-once", "startup-twice", "after-init", "cancel-startup", "recheck", "login-changed",
                     "warning", "json-diagnostic", "too-long", "eof-init", "silent", "eof-failure", "eof-result"] {
            let contract = modern.contains(mode) ? GroupArrangement.hostSchema :
                mode.hasPrefix("serial-") ? GroupArrangement.serialHostSchema : schema
            var root: String?
            let progress = Progress(totalUnitCount: 1)
            var previousRoot: String?
            var helpCount = 0, statuses = 0, lists = 0, turns = 0, sends = 0, preparations = 0
            var lastLogin = ContinuousClock.now
            var launched = lastLogin
            let mock: AntigravityGroupHost.Runner = { command, receive in
                if let root, root != command.root.path {
                    guard ["startup-once", "startup-twice", "recheck", "login-changed", "silent", "eof-failure"].contains(mode),
                          previousRoot == nil,
                          turns == 1, preparations == 0 else { throw Failure(reason: "unexpected restart") }
                    previousRoot = root
                }
                root = command.root.path
                guard command.environment["HOME"] == command.root.path + "/home",
                      command.environment["CFFIXED_USER_HOME"] == command.environment["HOME"],
                      Set(command.environment.keys) == ["HOME", "CFFIXED_USER_HOME", "PATH", "TMPDIR", "LC_ALL", "NO_COLOR", "CI"],
                      try fm.contentsOfDirectory(atPath: command.workspace.path).isEmpty else { throw Failure(reason: "context") }
                let args = command.arguments
                if args == ["--help"] {
                    helpCount += 1
                    _ = try receive(Data((mode == "old" ? "models" : help).utf8))
                    return
                }
                if args == ["--no-server", "help", "login"] {
                    helpCount += 1
                    _ = try receive(Data((mode == "no-status" ? "" : "--status").utf8))
                    return
                }
                if args == ["--no-server", "login", "--status"] {
                    lastLogin = .now
                    statuses += 1
                    if mode == "signed-out" || (mode == "login-changed" && statuses == 2) {
                        throw SourceError.unavailable("signed out")
                    }
                    if mode == "changed-client" { try Data("replacement".utf8).write(to: executable, options: .atomic) }
                    return
                }
                if args == ["--no-server", "models"] {
                    lists += 1
                    _ = try receive(Data("fixed\tFixed".utf8))
                    _ = try receive(Data("sample-high\tSample (High)\nsample-low      Sample (Low)".utf8))
                    return
                }
                turns += 1
                launched = .now
                let diagnostic = Data("Error: connection failed before startup".utf8)
                if mode == "warning" { _ = try receive(Data("warning".utf8)) }
                if mode == "json-diagnostic" { _ = try receive(Data(#"{"error":"failed""#.utf8)) }
                if mode == "too-long" { _ = try receive(diagnostic + Data(repeating: 32, count: 1024)) }
                if mode == "silent" && turns == 1 {
                    try AntigravityGroupHost.checkDeadline(now: 14, start: 0, deadline: 85, awaitingInit: true, receivedBytes: 0)
                    try AntigravityGroupHost.checkDeadline(now: 16, start: 0, deadline: 85, awaitingInit: true, receivedBytes: 1)
                    try AntigravityGroupHost.checkDeadline(now: 27, start: 0, deadline: 85, awaitingInit: false, receivedBytes: 0)
                    for (now, bytes) in [(26.0, 1), (86.0, 0)] {
                        do {
                            try AntigravityGroupHost.checkDeadline(now: now, start: 0, deadline: 85,
                                                                  awaitingInit: true, receivedBytes: bytes)
                            throw Failure(reason: "missing deadline")
                        } catch is SourceError {}
                    }
                    try AntigravityGroupHost.checkDeadline(now: 16, start: 0, deadline: 85, awaitingInit: true, receivedBytes: 0)
                    throw Failure(reason: "silent startup")
                }
                if mode == "eof-failure" && turns == 1 {
                    try AntigravityGroupHost.finishOutput(diagnostic, awaitingInput: true, receive: receive)
                    throw Failure(reason: "truncated startup")
                }
                if (["startup-once", "recheck", "cancel-startup", "login-changed"].contains(mode) && turns == 1)
                    || mode == "startup-twice" {
                    if mode == "cancel-startup" { progress.cancel() }
                    _ = try receive(diagnostic)
                    throw Failure(reason: "continued on an unverified connection")
                }
                func option(_ name: String) -> String? {
                    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
                    return args[i + 1]
                }
                let requested = mode == "unknown-model" ? "missing-low" : mode == "bad-effort" ? "sample-max" : "sample-low"
                guard Set(args.filter { $0.hasPrefix("--") }) == ["--no-server", "--settings", "--disable-slash-commands",
                      "--log-file", "--input-format", "--output-format", "--print-timeout", "--model", "--json-schema"],
                      option("--model") == requested, !args.joined().contains(prompt), option("--log-file") == "/dev/null",
                      option("--input-format") == "stream-json", option("--output-format") == "stream-json",
                      let policy = option("--settings"), let json = option("--json-schema"),
                      let settings = try JSONSerialization.jsonObject(with: Data(policy.utf8)) as? Object,
                      settings["toolPermission"] as? String == "strict", settings["agentMode"] as? String == "",
                      settings["allowNonWorkspaceAccess"] as? Bool == false,
                      let permissions = settings["permissions"] as? [String: [String]], permissions.count == 1,
                      Set(permissions["deny"] ?? []) == ["read_file(*)", "write_file(*)", "command(*)", "mcp(*)",
                                                        "read_url(*)", "execute_url(*)"] else { throw Failure(reason: "options") }
                let expected = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? Object
                guard let expected, (try JSONSerialization.jsonObject(with: contract) as? NSDictionary)?.isEqual(to: expected) == true
                else { throw Failure(reason: "output contract") }
                let id = UUID().uuidString
                func emit(_ event: Object) throws {
                    var data = try JSONSerialization.data(withJSONObject: event)
                    if mode == "duplicate-member" || mode == "decimal" {
                        let value = mode == "decimal" ? #""member":1.0"# : #""member":1,"member":1"#
                        data = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: #""member":1"#, with: value).utf8)
                    }
                    if mode == "decimal-after" {
                        data = Data(String(decoding: data, as: UTF8.self)
                            .replacingOccurrences(of: #""after":[1,2]"#, with: #""after":[1.0,2]"#).utf8)
                    }
                    guard let input = try receive(data) else { return }
                    sends += 1
                    guard input.last == 10, let request = try JSONSerialization.jsonObject(with: input) as? Object,
                          request["event"] as? String == "user", (request["message"] as? Object)?["content"] as? String == prompt
                    else { throw Failure(reason: "input") }
                }
                var info: Object = ["cwd": mode == "cwd" ? command.root.path : command.workspace.path,
                                    "model": mode == "no-effort" ? "sample" :
                                        ["wrong-model", "withdrawn"].contains(mode) ? "sample-high" : "sample-low",
                                    "permission_mode": mode == "permissions" ? "default" : "strict",
                                    "json_schema": mode == "wrong-schema" ? [:] : expected]
                if mode == "agent" { info["agent"] = "custom" }
                if mode == "legacy-init" { info["json_schema"] = try JSONSerialization.jsonObject(with: schema) }
                if mode == "recheck" { info["permission_mode"] = "default" }
                let header: Object = ["event": "init", "conversation_id": id, "init": info]
                if mode == "eof-init" {
                    try AntigravityGroupHost.finishOutput(JSONSerialization.data(withJSONObject: header),
                                                         awaitingInput: true, receive: receive)
                    throw Failure(reason: "received an init at EOF")
                }
                if mode != "unconfirmed" { try emit(header) }
                if mode == "after-init" { _ = try receive(diagnostic) }
                if mode == "duplicate" { try emit(header) }
                var step: Object = ["conversation_id": id, "step_type": mode == "tool" ? "tool" : "agent_response"]
                if mode == "subagent" { step["subagent_info"] = ["name": "other"] }
                try emit(["event": "step_update", "step_update": step])
                try emit(["event": "step_update", "step_update": ["conversation_id": id, "step_type": "finish"]])
                if mode == "incomplete" { return }
                var task: Object = ["member": 1, "task": "Discuss"]
                if modern.contains(mode) && mode != "missing-after" { task["after"] = mode == "invalid-after" ? [1] : [] }
                switch mode {
                case "zero": task["member"] = 0
                case "boolean": task["member"] = true
                case "fraction": task["member"] = 1.5
                case "empty": task["task"] = " "
                case "extra": task["execute"] = true
                default: break
                }
                var output: Object = ["reply": "Ready", "assignments": ["chat", "graph-chat"].contains(mode) ? [] : [task]]
                if (contract != schema && mode != "missing-calls") || mode == "unexpected-calls" { output["calls"] = [] }
                if ["graph", "decimal-after", "serial-graph"].contains(mode) {
                    output["assignments"] = [["member": 3, "task": "Draft", "after": []],
                                             ["member": 1, "task": "Check", "after": []],
                                             ["member": 2, "task": "Review", "after": [1, 2]]] as [Object]
                }
                if ["lookup", "mixed", "bad-arguments"].contains(mode) {
                    if mode != "mixed" { output = ["reply": "", "assignments": []] }
                    output["calls"] = [["action": "activity", "arguments": mode == "bad-arguments" ? #"{"q":[]}"# : #"{"limit":3}"#]]
                }
                var result: Object = ["conversation_id": mode == "foreign" ? UUID().uuidString : id,
                                      "status": mode == "denied" ? "ERROR" : "SUCCESS",
                                      "num_turns": mode == "resumed" ? 2 : 1,
                                      "json_schema": mode == "result-schema" ? [:] : expected, "structured_output": output]
                if mode == "legacy-result" { result["json_schema"] = try JSONSerialization.jsonObject(with: schema) }
                let response: Object = ["event": "result", "result": result]
                if mode == "eof-result" {
                    try AntigravityGroupHost.finishOutput(JSONSerialization.data(withJSONObject: response),
                                                         awaitingInput: false, receive: receive)
                } else {
                    try emit(response)
                }
            }
            let ok = ["ok", "chat", "lookup", "final", "startup-once", "silent", "eof-failure", "eof-result",
                      "graph", "graph-chat", "serial-plan"].contains(mode)
            do {
                let answer = try AntigravityGroupHost.withClient(executable: executable, cancellation: progress, run: mock) { client in
                    if mode == "ok" || mode == "withdrawn" {
                        let models = try client.models()
                        guard models.map(\.id) == ["sample"], models.first?.efforts == ["low", "high"] else {
                            throw Failure(reason: "catalog")
                        }
                    }
                    return try client.reply(prompt: {
                        preparations += 1
                        guard let deadline = AntigravityGroupHost.inputDeadline,
                              deadline >= lastLogin.advanced(by: .seconds(25)),
                              deadline <= launched.advanced(by: .seconds(25)) else {
                            throw Failure(reason: "startup budget does not belong to this launch")
                        }
                        if mode == "silent" {
                            let forwarded = try GroupHostInput.wait(progress) { AntigravityGroupHost.inputDeadline }
                            guard forwarded == deadline else { throw Failure(reason: "lost deadline at async handoff") }
                        }
                        return prompt
                    }, model: mode == "unknown-model" ? "missing" : "sample",
                       effort: mode == "bad-effort" ? "max" : mode == "invalid-slug" ? " --help" : "low",
                       schema: mode == "schema" ? Data(#"{"type":"object"}"#.utf8) : contract)
                }
                let order: [[Int]?] = ["chat", "graph-chat", "lookup"].contains(mode) ? [] :
                    mode == "graph" ? [[], [], [1, 2]] : mode == "final" ? [[]] : [nil]
                guard AntigravityGroupHost.inputDeadline == nil, ok,
                      let result = GroupArrangement.hostAnswer(answer, memberCount: order.count),
                      result.reply == (mode == "lookup" ? "" : "Ready"),
                      result.assignments.map(\.after) == order,
                      result.calls == (mode == "lookup" ? [.init(action: "activity", arguments: #"{"limit":3}"#)] : [])
                else { throw Failure(reason: "accepted " + mode) }
            } catch is CancellationError where mode == "cancel-startup" {}
            catch is SourceError where !ok && mode != "cancel-startup" {}
            if let previousRoot, fm.fileExists(atPath: previousRoot) || !directories.insert(previousRoot).inserted {
                throw Failure(reason: "initial client cleanup")
            }
            if let root, fm.fileExists(atPath: root) || !directories.insert(root).inserted { throw Failure(reason: "cleanup") }
            let blocked = ["old", "no-status", "signed-out", "schema", "changed-client", "invalid-slug"]
            let early = ["unconfirmed", "cwd", "wrong-model", "permissions", "wrong-schema", "legacy-init", "agent",
                         "no-effort", "unknown-model", "bad-effort", "withdrawn", "recheck", "cancel-startup", "startup-twice",
                         "warning", "json-diagnostic", "too-long", "eof-init", "login-changed"]
            let retried = ["startup-once", "startup-twice", "recheck", "silent", "eof-failure", "login-changed"].contains(mode)
            let expectedTurns = blocked.contains(mode) ? 0 : (retried && mode != "login-changed" ? 2 : 1)
            guard turns == expectedTurns, sends == ((blocked + early).contains(mode) ? 0 : 1),
                  preparations == sends, !retried || (statuses == 2 && previousRoot != nil),
                  !["ok", "withdrawn"].contains(mode) || (helpCount == 2 && statuses == 2 && lists == 1),
                  mode != "chat" || lists == 0,
                  mode != "signed-out" || lists == 0,
                  !["old", "no-status"].contains(mode) || statuses == 0 else { throw Failure(reason: "unexpected calls " + mode) }
        }
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class AntigravityGroupHostTests: XCTestCase {
    func testHost() throws { try AntigravityGroupHostChecks.run() }
}
#endif

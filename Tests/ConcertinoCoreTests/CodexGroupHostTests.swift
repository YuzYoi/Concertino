import Darwin
import Foundation
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import ConcertinoCore
#endif

enum CodexGroupHostChecks {
    struct Failure: Error { let reason: String }

    private static func queuedNotifications() throws {
        let queued = (0..<32).map { _ in CodexGroupFollowUp(prepare: { nil }, rejected: {}) }
        for post in queued { post.notify(); post.notify() }
        let head = queued[0]
        guard queued.allSatisfy({ $0.wakeDescriptor == nil }) else { throw Failure(reason: "queued pipes") }
        do {
            try head.withWakeSignal {
                guard let fd = head.wakeDescriptor else { throw Failure(reason: "missing wake descriptor") }
                var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&event, 1, 0) == 1, head.takeNotification(), !head.takeNotification(),
                      poll(&event, 1, 0) == 0 else { throw Failure(reason: "queued wake") }
                head.notify()
                throw CancellationError()
            }
        } catch is CancellationError {}
        guard queued.allSatisfy({ $0.wakeDescriptor == nil && $0.takeNotification() && !$0.takeNotification() })
        else { throw Failure(reason: "detached wake") }
    }

    static func run() async throws {
        try queuedNotifications()
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let command = root.appendingPathComponent("fixture")
        try fixture.write(to: command, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
        let schema = Data(#"""
        {"type":"object","required":["reply","assignments"],"additionalProperties":false,"properties":{
          "reply":{"type":"string"},"assignments":{"type":"array","items":{"type":"object","additionalProperties":false,
          "required":["member","task"],"properties":{"member":{"type":"integer"},"task":{"type":"string"}}}}}}
        """#.utf8)
        func runtime(_ mode: String) throws -> CodexGroupHost.Runtime {
            let home = root.appendingPathComponent(mode)
            try fm.createDirectory(at: home, withIntermediateDirectories: false)
            return .init(command: command, codexHome: home, timeout: mode.hasSuffix("timeout") ? 1 : 5)
        }
        func cancelWhenRunning<T: Sendable>(_ work: Task<T, Error>, marker: URL) async throws {
            defer { work.cancel() }
            let limit = ContinuousClock.now + .seconds(3)
            while !fm.fileExists(atPath: marker.path), ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
            guard fm.fileExists(atPath: marker.path) else { throw Failure(reason: "fixture did not reach request") }
        }
        func checkSingleRequest(_ marker: URL) throws {
            let calls = try String(contentsOf: marker, encoding: .utf8).split(separator: "\n")
            guard calls.count == 1, !fm.fileExists(atPath: String(calls[0])) else {
                throw Failure(reason: "repeated request or abandoned workspace")
            }
        }
        let catalog = try runtime("models").models()
        guard catalog.map(\.id) == ["sample"], catalog.first?.efforts == ["medium"] else { throw Failure(reason: "catalog") }
        let listing = try runtime("cancel-list")
        let listMarker = listing.codexHome.appendingPathComponent("called")
        let query = Task.detached { try listing.models() }
        try await cancelWhenRunning(query, marker: listMarker)
        let cancelled = ContinuousClock.now
        guard case .failure(is CancellationError) = await query.result, cancelled.duration(to: .now) < .seconds(2)
        else { throw Failure(reason: "cancel-list") }
        try checkSingleRequest(listMarker)
        let denied = ["key", "signed-out", "missing-method", "unexpected-token", "invalid-status",
                      "account-error", "legacy-key", "legacy-empty"]
        let blocked = denied + ["old", "numeric", "persistent", "project", "environment", "tools", "network", "instructions",
                                "wrong-model", "wrong-effort", "hidden", "unknown", "schema", "oversize"]
        let successful = ["good", "no-token-field", "legacy", "inline", "unrelated-errors"]
        let terminal = ["terminal-before", "terminal-after"]
        for mode in blocked + successful + terminal + ["malformed", "blank", "long", "foreign", "partial", "extra",
                               "zero", "boolean", "duplicate-member", "fractional", "refused", "tool-call", "command", "started", "tool-item",
                               "raw-call", "hook", "reroute", "exit", "timeout", "cancel"] {
            let server = try runtime(mode)
            let marker = server.codexHome.appendingPathComponent("called")
            let prompt = mode == "oversize" ? String(repeating: "x", count: 64_001) : "Fixture only"
            let work = Task {
                try await server.reply(prompt: { prompt }, model: mode == "hidden" ? "private" : "sample",
                                       effort: mode == "unknown" ? "high" : "medium", schema: mode == "schema" ? Data("{}".utf8) : schema)
            }
            if mode == "cancel" { try await cancelWhenRunning(work, marker: marker) }
            let sent = !blocked.contains(mode)
            switch await work.result {
            case .success(let response):
                guard successful.contains(mode), response == #"{"assignments":[{"member":1,"task":"Review"}],"reply":"ok"}"#
                else { throw Failure(reason: mode) }
            case .failure(is CancellationError) where mode == "cancel": break
            case .failure(CodexGroupHost.Failure.timeout) where mode == "timeout": break
            case .failure(CodexGroupHost.Failure.unavailable) where terminal.contains(mode): break
            case .failure(is CodexGroupHost.Failure) where !(successful + terminal + ["cancel", "timeout"]).contains(mode): break
            default: throw Failure(reason: mode)
            }
            guard fm.fileExists(atPath: marker.path) == sent else { throw Failure(reason: mode + " sent") }
            if sent { try checkSingleRequest(marker) }
            if denied.contains(mode) || successful.contains(mode) {
                let profile = server.codexHome.appendingPathComponent("profile")
                let listed = server.codexHome.appendingPathComponent("listed")
                try checkSingleRequest(server.codexHome.appendingPathComponent("auth"))
                if mode.hasPrefix("legacy") { try checkSingleRequest(profile) }
                guard fm.fileExists(atPath: profile.path) == mode.hasPrefix("legacy"),
                      fm.fileExists(atPath: listed.path) == sent else { throw Failure(reason: mode + " login") }
            }
        }

        for mode in ["graph", "graph-chat", "graph-omitted", "graph-forward", "graph-decimal",
                     "legacy-graph", "serial-plan", "serial-graph"] {
            let server = try runtime(mode)
            let contract = mode.hasPrefix("serial-") ? GroupArrangement.serialHostSchema :
                mode == "legacy-graph" ? schema : GroupArrangement.hostSchema
            let valid = ["graph", "graph-chat", "serial-plan"].contains(mode)
            do {
                let answer = try await server.reply(prompt: { "Fixture only" }, model: "sample", effort: "medium",
                                                    schema: contract)
                let order: [[Int]?] = mode == "graph-chat" ? [] : mode == "serial-plan" ? [nil] : [[], [], [1, 2]]
                guard valid, let decoded = GroupArrangement.hostAnswer(answer, memberCount: order.count),
                      decoded.reply == "ok", decoded.calls.isEmpty, decoded.assignments.map(\.after) == order
                else { throw Failure(reason: mode) }
            } catch is CodexGroupHost.Failure where !valid {}
            try checkSingleRequest(server.codexHome.appendingPathComponent("called"))
        }

        // An app lookup reuses the verified process, account and ephemeral thread.
        // Refuse a replayed turn, missing schema field, unbounded calls or a lost grant.
        for mode in ["lookup-once", "lookup-twice", "lookup-timeout", "lookup-replay", "lookup-more",
                     "lookup-omit", "lookup-withdrawn", "lookup-oversize", "lookup-cancel"] {
            let server = try runtime(mode)
            let marker = server.codexHome.appendingPathComponent("called")
            let operation = Task {
                try await server.reply(prompt: { "Fixture only" }, model: "sample", effort: "medium",
                                       schema: GroupArrangement.hostSchema, lookup: { response in
                    guard let request = GroupArrangement.hostAnswer(response, memberCount: 0),
                          request.calls.map(\.action) == ["usage"] else { throw Failure(reason: mode) }
                    if mode == "lookup-withdrawn" { return nil }
                    if mode == "lookup-oversize" { return String(repeating: "x", count: 64_001) }
                    if mode == "lookup-cancel" { throw CancellationError() }
                    if mode == "lookup-timeout" { try await Task.sleep(for: .milliseconds(1150)) }
                    return "Scoped result"
                })
            }
            let success = ["lookup-once", "lookup-timeout", "lookup-twice"].contains(mode)
            switch await operation.result {
            case .success(let text):
                guard success, GroupArrangement.hostAnswer(text, memberCount: 0)?.reply == "verified" else {
                    throw Failure(reason: mode)
                }
            case .failure(is CancellationError) where mode == "lookup-cancel": break
            case .failure(is CodexGroupHost.Failure) where !success && mode != "lookup-cancel": break
            default: throw Failure(reason: mode)
            }
            let requests = try String(contentsOf: marker, encoding: .utf8).split(separator: "\n")
            let expected = ["lookup-once": 2, "lookup-timeout": 2, "lookup-twice": 3, "lookup-replay": 2, "lookup-more": 3][mode] ?? 1
            guard Set(requests).count == 1, requests.count == expected,
                  !fm.fileExists(atPath: String(requests[0])) else { throw Failure(reason: mode + " process") }
        }

        let early = ["early-text", "early-end", "early-raw", "early-start", "early-snapshot"]
        let original = early + ["empty", "during-prepare", "reject", "busy"]
        let noSend = early + ["empty", "during-prepare", "too-long", "cancel-prepare"]
        let repeated = ["twice", "second-refused", "second-ambiguous"]
        for mode in original + repeated + ["accept", "wrong-turn", "wrong-thread", "wrong-id", "unknown", "no-id", "timeout", "exit",
                                "rate-limit", "service-unavailable",
                                "after-ack", "partial-write", "item-before", "raw-before", "end-before", "tool",
                                "too-long", "cancel-prepare"] {
            let server = try runtime("steer-" + mode)
            let home = server.codexHome
            let prepared = home.appendingPathComponent("prepared")
            let rejected = home.appendingPathComponent("rejected")
            let steered = home.appendingPathComponent("steered")
            let second = home.appendingPathComponent("second")
            let follow = CodexGroupFollowUp(maximumSupplements: repeated.contains(mode) ? 2 : 1, prepare: {
                if repeated.contains(mode), FileManager.default.fileExists(atPath: prepared.path) {
                    try Data().write(to: home.appendingPathComponent("preparedAgain"), options: .withoutOverwriting)
                    return "Correction"
                }
                try Data().write(to: prepared, options: .withoutOverwriting)
                switch mode {
                case "empty": return nil
                case "during-prepare": try await waitForMarker(home.appendingPathComponent("delivered"))
                case "too-long": return String(repeating: "x", count: 64_001)
                case "partial-write": return String(repeating: "\u{1}", count: 64_000)
                case "cancel-prepare": try await Task.sleep(for: .seconds(10))
                default: break
                }
                return "Follow-up"
            }, rejected: { try Data().write(to: rejected, options: .withoutOverwriting) })
            if mode != "accept" { follow.notify() }
            let work = Task {
                try await server.reply(prompt: { "Fixture only" }, model: "sample", effort: "medium",
                                       schema: schema, followUp: follow)
            }
            defer { work.cancel() }
            if mode == "accept" {
                try await waitForMarker(home.appendingPathComponent("ready"))
                follow.notify()
                try Data().write(to: home.appendingPathComponent("notified"))
                try await waitForMarker(steered)
                follow.notify()
                try Data().write(to: home.appendingPathComponent("again"))
            }
            if repeated.contains(mode) {
                try await waitForMarker(steered)
                follow.notify()
                try await waitForMarker(second)
                follow.notify()
            }
            if mode == "cancel-prepare" { try await cancelWhenRunning(work, marker: prepared) }
            switch await work.result {
            case .success(let text):
                let expected = mode == "twice" ? "corrected" : ["accept", "second-refused"].contains(mode) ? "updated" : "original"
                guard (expected != "original" || original.contains(mode)), text == #"{"assignments":[],"reply":"\#(expected)"}"#
                else { throw Failure(reason: "wrong answer for " + mode) }
            case .failure(is CancellationError) where mode == "cancel-prepare": break
            case .failure(CodexGroupHost.Failure.timeout):
                guard mode == "timeout" else { throw Failure(reason: "unexpected timeout " + mode) }
            case .failure(is CodexGroupHost.Failure) where !original.contains(mode)
                && !["accept", "twice", "second-refused", "cancel-prepare", "timeout"].contains(mode): break
            default: throw Failure(reason: mode)
            }
            try checkSingleRequest(home.appendingPathComponent("called"))
            guard follow.wakeDescriptor == nil,
                  fm.fileExists(atPath: prepared.path) == !early.contains(mode),
                  fm.fileExists(atPath: rejected.path) == ["reject", "busy", "during-prepare", "second-refused"].contains(mode),
                  fm.fileExists(atPath: steered.path) == !noSend.contains(mode) else { throw Failure(reason: "delivery " + mode) }
            if !noSend.contains(mode) { try checkSingleRequest(steered) }
            if repeated.contains(mode) { try checkSingleRequest(second) }
        }
    }

    private static func waitForMarker(_ marker: URL) async throws {
        let limit = ContinuousClock.now + .seconds(3)
        while !FileManager.default.fileExists(atPath: marker.path) {
            guard ContinuousClock.now < limit else { throw Failure(reason: marker.lastPathComponent) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static let fixture = #"""
    #!/usr/bin/python3 -B
    import json, os, select, sys, uuid, time
    home, cwd = os.environ['CODEX_HOME'], os.getcwd()
    mode = os.path.basename(home)
    assert cwd == os.environ["HOME"] and cwd != home and not os.listdir(cwd)
    assert 'OPENAI_API_KEY' not in os.environ and 'CODEX_THREAD_ID' not in os.environ
    assert sys.argv[1:4] == ['app-server','--forced-login-method','chatgpt']
    assert 'notify=[]' in sys.argv and 'hooks' in sys.argv and 'plugins' in sys.argv
    thread, turn = str(uuid.uuid4()), str(uuid.uuid4())
    def send(obj): print(json.dumps(obj), flush=True)
    def called(name="called"):
        with open(os.path.join(home,name),"a") as f: print(cwd,file=f)
    def wait_for(name):
        until = time.monotonic()+3
        while not os.path.exists(os.path.join(home,name)):
            assert time.monotonic() < until
            time.sleep(.005)
    def answer(text='original',item_only=False):
        item = dict(type='agentMessage',phase='final_answer',text=json.dumps(dict(reply=text,assignments=[])))
        send(dict(method="item/completed",params=dict(threadId=thread,turnId=turn,item=item)))
        if not item_only:
            send(dict(method="turn/completed",params=dict(threadId=thread,turn=dict(id=turn,status="completed",items=[item]))))
    def failure(owner=thread, target=turn, retry=False):
        send(dict(method="error",params=dict(threadId=owner,turnId=target,willRetry=retry,error=dict(message="fixture"))))
    def raw(**item):
        send(dict(method="rawResponseItem/completed",params=dict(threadId=thread,turnId=turn,item=item)))
    rounds = 0
    for line in sys.stdin:
        request = json.loads(line)
        method, p = request.get("method"), request.get("params")
        if method == "initialize":
            assert p['capabilities']['experimentalApi']
            result = {}
        elif method == "initialized": continue
        elif method == "getAuthStatus":
            assert p == dict(includeToken=False,refreshToken=False)
            called("auth")
            if mode.startswith("legacy") or mode == "account-error":
                code = -32601 if mode.startswith("legacy") else -32603
                send(dict(id=request['id'],error=dict(code=code,message="fixture")))
                continue
            result = dict(authMethod="chatgpt",authToken=None)
            if mode == "key": result["authMethod"] = "apikey"
            if mode == "signed-out": result["authMethod"] = None
            if mode == "missing-method": del result["authMethod"]
            if mode == "unexpected-token": result["authToken"] = "fixture"
            if mode == "invalid-status": result = []
            if mode == "no-token-field": del result["authToken"]
        elif method == "account/read":
            called("profile")
            assert p["refreshToken"] is False
            result = dict(account=dict(type="apiKey" if mode == "legacy-key" else "chatgpt"))
            if mode == "legacy-empty": result = dict(account=None)
        elif method == "model/list":
            called("listed")
            assert p['modelProvider'] == "openai"
            if mode == "cancel-list":
                called()
                continue
            levels = [dict(reasoningEffort="medium")]
            result = dict(data=[dict(model="private",hidden=True,supportedReasoningEfforts=levels),
                                dict(model="empty"),dict(model="sample",supportedReasoningEfforts=levels)])
            if mode == 'good':
                assert 'cursor' not in p
                result['nextCursor'] = 'not-needed'
        elif method == "thread/start":
            assert "Fixture only" not in line and p["config"]["model_reasoning_effort"] == "medium"
            assert p["ephemeral"] and p["isolatedDynamicTools"] and p["dynamicTools"] == p["environments"] == p["runtimeWorkspaceRoots"] == []
            assert p["cwd"] == cwd and p["sandbox"] == "read-only" and p["approvalPolicy"] == "never" and not p["allowProviderModelFallback"]
            common = dict(cwd=cwd,model=p['model'],modelProvider=p['modelProvider'],reasoningEffort='medium')
            data = dict(common,id=thread,turns=[],environments=[],ephemeral=True,projectId=None,path=None,
                        parentThreadId=None,attachedToThreadId=None,forkedFromId=None)
            result = dict(common,thread=data,isolatedDynamicTools=True,instructionSources=[],runtimeWorkspaceRoots=[],
                          approvalPolicy='never',sandbox=dict(type='readOnly',networkAccess=False))
            if mode == 'old': del result['isolatedDynamicTools']
            if mode == 'numeric': result['isolatedDynamicTools'] = 1
            if mode == 'tools': result['isolatedDynamicTools'] = False
            if mode == 'persistent': data['ephemeral'] = False
            if mode == 'environment': data['environments'] = ['local']
            if mode == 'project': data['projectId'] = 'workspace'
            if mode == 'instructions': result['instructionSources'] = ['AGENTS.md']
            if mode == 'network': result['sandbox']['networkAccess'] = True
            if mode == 'wrong-model': data['model'] = 'fallback'
            if mode == 'wrong-effort': result['reasoningEffort'] = 'low'
        elif method == "turn/start":
            called()
            assert p['threadId'] == thread and p['effort'] == "medium" and p['model'] == "sample"
            if mode.startswith("lookup-"):
                rounds += 1
                assert p['outputSchema']['required'] == ['reply', 'assignments', 'calls']
                assert p['environments'] == p['runtimeWorkspaceRoots'] == []
                assert p['input'] == [dict(type='text',text='Fixture only' if rounds == 1 else 'Scoped result')]
                if rounds > 1 and mode != 'lookup-replay': turn = str(uuid.uuid4())
                send(dict(id=request['id'],result=dict(turn=dict(id=turn,status='inProgress'))))
                more = rounds == 1 or mode == 'lookup-more' or (rounds == 2 and mode == 'lookup-twice')
                value = dict(reply='' if more else 'verified',assignments=[],
                             calls=[dict(action='usage',arguments='{}')] if more else [])
                if mode == 'lookup-omit': value = dict(reply='verified',assignments=[])
                item = dict(type='agentMessage',phase='final_answer',text=json.dumps(value))
                send(dict(method="turn/completed",params=dict(threadId=thread,turn=dict(id=turn,status="completed",items=[item]))))
                continue
            assert p['input'] == [dict(type='text',text='Fixture only')] and p['environments'] == p['runtimeWorkspaceRoots'] == []
            assert p['outputSchema']['properties']['assignments']['items']['additionalProperties'] is False
            if mode.startswith('steer-'):
                snapshot = dict(id=turn,status='inProgress')
                if mode == 'steer-accept':
                    raw(type='message',role='user')
                    raw(type='reasoning',role='assistant')
                    send(dict(method='item/agentMessage/delta',params=dict(threadId=thread,turnId='other',delta='{')))
                if mode == 'steer-early-raw': raw(type='message',role='assistant')
                if mode in ('steer-early-start','steer-early-snapshot'):
                    active = dict(snapshot,items=[dict(type='agentMessage',text='already started')])
                    if mode == 'steer-early-start': send(dict(method='turn/started',params=dict(threadId=thread,turn=active)))
                    else: snapshot = active
                if mode == 'steer-early-text':
                    send(dict(method='item/agentMessage/delta',params=dict(threadId=thread,turnId=turn,delta='{')))
                if mode == 'steer-early-end': answer()
                send(dict(id=request['id'],result=dict(turn=snapshot)))
                if mode == 'steer-accept':
                    # Go silent after the acknowledgement. The original answer
                    # wins if no supplement arrives before the next 250 ms tick.
                    time.sleep(.02)
                    called('ready')
                    wait_for('notified')
                    if not select.select([sys.stdin], [], [], .17)[0]: answer()
                if mode.startswith('steer-early-') and mode != 'steer-early-end': answer()
                if mode in ('steer-during-prepare','steer-empty'):
                    wait_for('prepared')
                    answer()
                    called('delivered')
                    sys.exit(0)
                if mode == 'steer-partial-write':
                    assert len(sys.stdin.read(128)) == 128
                    called('steered')
                    sys.exit(0)
                continue
            if mode == 'exit': sys.exit(0)
            if mode == 'tool-call':
                send(dict(id=99,method='item/tool/call',params={}))
                assert 'error' in json.loads(next(sys.stdin))
                sys.exit(0)
            if mode in ('timeout','cancel','terminal-before','terminal-after'):
                if mode == 'terminal-before': failure()
                send(dict(id=request['id'],result=dict(turn=dict(id=turn,status='inProgress'))))
                if mode == 'terminal-after': failure()
                continue
            if mode == 'unrelated-errors':
                failure(owner='other')
                failure(target='other')
                send(dict(id=request['id'],result=dict(turn=dict(id=turn,status='inProgress'))))
                failure(owner='other')
                failure(target='other')
                failure(retry=True)
                failure(retry=0)
            payload = dict(reply='ok',assignments=[dict(member=1,task='Review')])
            if mode.startswith("graph") or mode == "legacy-graph" or mode.startswith("serial-"):
                expected = p['outputSchema']['properties']['assignments']['items']
                if mode.startswith("graph"):
                    assert expected['required'] == ['member', 'task', 'after']
                    assert expected['properties']['after'] == dict(type='array',items=dict(type='integer'))
                else: assert expected['required'] == ['member', 'task']
                if mode != "legacy-graph": payload['calls'] = []
                if mode == "graph-chat": payload['assignments'] = []
                elif mode == "graph":
                    payload['assignments'] = [dict(member=3,task='Draft',after=[]),dict(member=1,task='Check',after=[]),
                                              dict(member=2,task='Review',after=[1,2])]
                elif mode not in ("graph-omitted","serial-plan"):
                    source = 1.0 if mode == "graph-decimal" else 2 if mode == "graph-forward" else 1
                    payload['assignments'] = [dict(member=2,task='Draft',after=[]),dict(member=1,task='Review',after=[source])]
            if mode == "blank": payload = dict(reply='   ',assignments=[])
            if mode == "long": payload["reply"] = "x"*64000
            if mode == "extra": payload["action"] = "run"
            if mode == "boolean": payload["assignments"][0]["member"] = True
            if mode == "zero": payload["assignments"][0]["member"] = 0
            text = "{}" if mode == "malformed" else json.dumps(payload,separators=(',',':'))
            if mode == "duplicate-member": text = text.replace('"member":1', '"member":1,"member":2')
            if mode == "fractional": text = text.replace('"member":1', '"member":1.0')
            item = dict(type="agentMessage",text=text,phase="partial_answer" if mode == "partial" else "final_answer")
            if mode in ('command', 'started', 'raw-call', 'hook', 'reroute'):
                name = {'command':'item/completed','started':'item/started','raw-call':'rawResponseItem/completed',
                        'hook':'hook/started','reroute':'model/rerouted'}[mode]
                kind = {'command':'commandExecution','started':'fileChange','raw-call':'function_call'}.get(mode)
                send(dict(method=name,params=dict(threadId=thread,turnId=turn,item=dict(type=kind))))
            if mode not in ("inline","tool-item"):
                send(dict(method="item/completed",params=dict(threadId=thread,turnId="other" if mode=="foreign" else turn,item=item)))
            items = [dict(type="mcpToolCall"),item] if mode=="tool-item" else [item] if mode=="inline" else []
            send(dict(method="turn/completed",params=dict(threadId=thread,turn=dict(id=turn,status="failed" if mode=="refused" else "completed",
                                                                                 items=items))))
            if mode == 'unrelated-errors': continue
            result = dict(turn=dict(id=turn,status="inProgress"))
        elif method == "turn/steer":
            if mode in ("steer-twice","steer-second-refused","steer-second-ambiguous") and os.path.exists(os.path.join(home,"steered")):
                assert p == dict(threadId=thread,expectedTurnId=turn,input=[dict(type="text",text="Correction")])
                called("second")
                if mode == "steer-second-ambiguous": sys.exit(0)
                if mode == "steer-second-refused":
                    send(dict(id=request['id'],error=dict(code=-32001,message="busy")))
                    answer("updated")
                else:
                    send(dict(id=request["id"],result=dict(turnId=turn)))
                    answer("corrected")
                continue
            assert p == dict(threadId=thread,expectedTurnId=turn,input=[dict(type="text",text="Follow-up")])
            called("steered")
            if mode == "steer-exit": sys.exit(0)
            if mode == "steer-timeout": continue
            if mode == "steer-item-before": answer(item_only=True)
            if mode == "steer-raw-before": raw(type='agent_message')
            if mode in ("steer-reject","steer-end-before"): answer()
            if mode in ("steer-rate-limit","steer-service-unavailable"):
                # A generic service error is not a definitive rejection of this supplement.
                code = 429 if mode == "steer-rate-limit" else 503
                send(dict(id=request['id'],error=dict(code=code,message="Unavailable")))
                continue
            if mode in ("steer-reject","steer-busy","steer-unknown"):
                message = "no active turn to steer" if mode == "steer-reject" else "unknown outcome"
                code = -32001 if mode == "steer-busy" else -32600
                send(dict(id=request['id'],error=dict(code=code,message=message)))
                if mode != "steer-reject": answer()
                continue
            if mode == "steer-tool":
                send(dict(method='item/started',params=dict(threadId=thread,turnId=turn,item=dict(type='commandExecution'))))
            receipt = {} if mode == "steer-no-id" else dict(turnId='other' if mode == "steer-wrong-turn" else turn)
            if mode == "steer-wrong-thread": receipt['threadId'] = 'other'
            if mode == "steer-wrong-id": send(dict(id=request['id']+1,result=receipt))
            send(dict(id=request['id'],result=receipt))
            if mode in ("steer-twice","steer-second-refused","steer-second-ambiguous"): continue
            if mode == "steer-after-ack": sys.exit(0)
            if mode == "steer-accept": wait_for('again')
            answer('updated')
            continue
        else: sys.exit(1)
        send(dict(id=request["id"],result=result))
    """#
}

#if !CONCERTINO_PORTABLE_TEST
final class CodexGroupHostTests: XCTestCase {
    func testEphemeralManager() async throws { try await CodexGroupHostChecks.run() }
}
#endif

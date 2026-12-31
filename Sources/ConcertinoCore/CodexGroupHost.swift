import CoreFoundation
import Darwin
import Foundation
import os

/// The app owns queued text. A notification only tells this turn to ask for it.
public final class CodexGroupFollowUp: Sendable {
    private typealias Signal = (reader: Int32, writer: Int32)
    private struct State: Sendable {
        var pending = false
        var waiting = false
        var signal: Signal?

        func wake() {
            guard let signal else { return }
            var byte: UInt8 = 1
            while Darwin.write(signal.writer, &byte, 1) < 0 && errno == EINTR {}
        }
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    // The flag owns the notification. The pipe only interrupts a silent
    // app-server read, so a missing pipe can use the original timed check.
    private static func makeSignal() -> Signal? {
        var ends = [Int32](repeating: -1, count: 2)
        guard Darwin.pipe(&ends) == 0 else { return nil }
        for fd in ends {
            guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
                for end in ends { Darwin.close(end) }
                return nil
            }
        }
        return (ends[0], ends[1])
    }
    var wakeDescriptor: Int32? { state.withLock { $0.signal?.reader } }
    let maximumSupplements: Int
    let prepare: @Sendable () async throws -> String?
    let rejected: @Sendable () async throws -> Void

    /// Each accepted supplement must advance the caller's cursor. The default
    /// protects callers that only know how to prepare a single extra input.
    public init(maximumSupplements: Int = 1, prepare: @escaping @Sendable () async throws -> String?,
                rejected: @escaping @Sendable () async throws -> Void) {
        self.maximumSupplements = maximumSupplements
        self.prepare = prepare
        self.rejected = rejected
    }

    // Queued posts hold no descriptors. Arm before the first check, and
    // detach under the same lock as notify before closing either end.
    func withWakeSignal<T>(_ wait: () throws -> T) throws -> T {
        try state.withLock { value in
            guard !value.waiting else { throw CodexGroupHost.Failure.invalid }
            value.waiting = true
            value.signal = Self.makeSignal()
            if value.pending { value.wake() }
        }
        defer {
            state.withLock { value in
                value.waiting = false
                if let signal = value.signal {
                    value.signal = nil
                    Darwin.close(signal.reader)
                    Darwin.close(signal.writer)
                }
            }
        }
        return try wait()
    }

    public func notify() {
        state.withLock { value in
            guard !value.pending else { return }
            value.pending = true
            value.wake()
        }
    }

    func takeNotification() -> Bool {
        state.withLock { value in
            guard value.pending else { return false }
            value.pending = false
            if let signal = value.signal {
                var byte: UInt8 = 0
                while Darwin.read(signal.reader, &byte, 1) < 0 && errno == EINTR {}
            }
            return true
        }
    }
}

/// A new, tool-free, ephemeral thread per request. No session ID or project is accepted.
public enum CodexGroupHost {
    private typealias Object = CodexAppServer.Object
    private struct PreparationError: Error { let cause: Error }
    enum Failure: Error { case unavailable, incompatible, invalid, timeout }

    public static func models() throws -> [ReplyCatalog.Model] {
        try Task.checkCancellation()
        return try Runtime.installed().models()
    }

    public static func reply(prompt: @escaping @Sendable () async throws -> String, model: String, effort: String,
                             schema: Data, followUp: CodexGroupFollowUp? = nil,
                             lookup: GroupHostLookup? = nil) async throws -> String {
        try await Runtime.installed().reply(prompt: prompt, model: model, effort: effort, schema: schema,
                                            followUp: followUp, lookup: lookup)
    }

    struct Runtime: Sendable {
        let command: URL
        let codexHome: URL
        var timeout: TimeInterval = 90

        static func installed() throws -> Self {
            let fm = FileManager.default
            let directories = [URL(fileURLWithPath: "/Applications"), fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
            for path in ["ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                         "Codex.app/Contents/Resources/codex"] {
                for directory in directories {
                    let url = directory.appendingPathComponent(path)
                    if fm.isExecutableFile(atPath: url.path) {
                        return Self(command: url, codexHome: LocalIndex.codexDirectory())
                    }
                }
            }
            throw Failure.unavailable
        }

        func models() throws -> [ReplyCatalog.Model] {
            let models = try withServer(timeout: min(timeout, 15)) { _, _, models, _ in models }
            try Task.checkCancellation()
            return models
        }

        func reply(prompt: @escaping @Sendable () async throws -> String, model: String, effort: String,
                   schema: Data, followUp: CodexGroupFollowUp? = nil,
                   lookup: GroupHostLookup? = nil) async throws -> String {
            try await GroupHostInput.run(prepare: prompt) { cancellation, input in
                guard let output = GroupArrangement.checkedHostSchema(schema),
                      ReplyOptions.validID(model), ReplyOptions.validID(effort) else { throw Failure.invalid }
                return try withServer(timeout: timeout, cancellation: cancellation, selected: model) { server, cwd, models, resetTimeout in
                    guard models.contains(where: { $0.id == model && $0.efforts.contains(effort) }) else { throw Failure.invalid }
                    let thread = try start(server, cwd: cwd, model: model, effort: effort)
                    let text: String
                    do { text = try input() }
                    catch { throw PreparationError(cause: error) }
                    guard text.utf8.count <= 64_000, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    else { throw Failure.invalid }
                    var seen = Set<String>()
                    var prompt = text
                    for round in 0...2 {
                        let response = try turn(server, thread: thread, prompt: prompt, schema: output, model: model,
                                                effort: effort, followUp: round == 0 ? followUp : nil,
                                                cancellation: cancellation, seen: &seen)
                        guard let lookup, let answer = GroupArrangement.hostAnswer(response, memberCount: Int.max),
                              !answer.calls.isEmpty else { return response }
                        guard round < 2 else { throw Failure.invalid }
                        // Only the app can execute these typed requests. Stay in this
                        // one ephemeral thread to avoid a second login and startup.
                        let next: String?
                        do { next = try GroupHostInput.wait(cancellation) { try await lookup(response) } }
                        catch { throw PreparationError(cause: error) }
                        guard let next, next.utf8.count <= 64_000,
                              !next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalid }
                        // App approval may have used most of the previous turn's budget.
                        // Do not lose the result or repeat the action after a slow approval.
                        resetTimeout()
                        prompt = next
                    }
                    throw Failure.invalid
                }
            }
        }

        private func withServer<T>(timeout: TimeInterval, cancellation: Progress? = nil, selected: String? = nil,
                                   perform: (CodexAppServer, String, [ReplyCatalog.Model], () -> Void) throws -> T) throws -> T {
            var deadline = ProcessInfo.processInfo.systemUptime + timeout
            func check() throws {
                try Task.checkCancellation()
                if cancellation?.isCancelled == true { throw CancellationError() }
                if ProcessInfo.processInfo.systemUptime >= deadline { throw Failure.timeout }
            }
            try check()
            let fm = FileManager.default
            let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: scratch) }
            // getcwd() reports /private/var even when Foundation abbreviates the same directory to /var.
            guard let path = realpath(scratch.path, nil) else { throw Failure.unavailable }
            defer { free(path) }
            let cwd = String(cString: path)
            // Keep native sign-in in Codex. Do not inherit API keys, shell overrides or client context.
            let environment = ["HOME": cwd, "CFFIXED_USER_HOME": cwd, "TMPDIR": cwd + "/",
                               "LANG": "en_US.UTF-8", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
            let arguments = ["--forced-login-method", "chatgpt", "--disable", "hooks", "--disable", "plugins",
                             "--disable", "shell_snapshot", "--disable", "shell_tool", "--disable", "memories",
                             "--disable", "external_agent_memory_import", "-c", "notify=[]", "-c", "model_provider=\"openai\"",
                             "-c", "web_search=\"disabled\"", "-c", "history.persistence=\"none\"", "-c", "analytics.enabled=false"]
            do {
                let server = try CodexAppServer(command: command, home: scratch, codexHome: codexHome,
                                                arguments: arguments, environment: environment)
                defer { server.close() }
                server.checkIO = check
                server.onNotification = checkNotification
                try server.initialize(experimental: true)
                try Self.checkLogin(server)
                let match: ((Object) -> Bool)? = selected.map { id in
                    { $0["model"] as? String == id && $0["hidden"] as? Bool != true }
                }
                let models = try server.replyModels(provider: "openai", until: match).filter { !$0.efforts.isEmpty }
                guard !models.isEmpty else { throw Failure.unavailable }
                let value = try perform(server, cwd, models) {
                    deadline = ProcessInfo.processInfo.systemUptime + timeout
                }
                try check()
                return value
            } catch let issue as PreparationError {
                throw issue.cause
            } catch let issue as Failure {
                throw issue
            } catch {
                try check()
                // Raw server diagnostics can quote input, account metadata or configuration.
                throw Failure.unavailable
            }
        }

        // Check the native sign-in on every process without fetching a
        // profile or requesting a token. Only an unsupported RPC can use
        // the older account check. Never retry a denial or ambiguous result.
        private static func checkLogin(_ server: CodexAppServer) throws {
            do {
                let status = try server.request("getAuthStatus", ["includeToken": false, "refreshToken": false])
                guard status["authMethod"] as? String == "chatgpt",
                      status["authToken"] == nil || status["authToken"] is NSNull else { throw Failure.unavailable }
            } catch let error as CodexAppServer.RequestError where error.code == -32601 {
                let status = try server.request("account/read", ["refreshToken": false])
                guard (status["account"] as? Object)?["type"] as? String == "chatgpt" else { throw Failure.unavailable }
            }
        }
    }

    private static func start(_ server: CodexAppServer, cwd: String, model: String, effort: String) throws -> String {
        let reply = try server.request("thread/start", [
            "model": model, "modelProvider": "openai", "allowProviderModelFallback": false,
            "config": ["model_reasoning_effort": effort, "web_search": "disabled"],
            "isolatedDynamicTools": true, "dynamicTools": [], "ephemeral": true, "environments": [],
            "cwd": cwd, "runtimeWorkspaceRoots": [], "sandbox": "read-only", "approvalPolicy": "never",
            "baseInstructions": "You are a group conversation manager. Use Concertino calls for information and requested changes. Never claim execution without a successful result.",
            "developerInstructions": "Use only supplied conversation data and member numbers. Return only the requested JSON object."
        ])
        // Older servers silently ignore experimental parameters. Verify before sending any user content.
        guard boolean(reply["isolatedDynamicTools"], is: true), let thread = reply["thread"] as? Object,
              boolean(thread["ephemeral"], is: true), let id = thread["id"] as? String, UUID(uuidString: id) != nil,
              ["projectId", "path", "parentThreadId", "forkedFromId", "attachedToThreadId"].allSatisfy({ thread[$0] is NSNull }),
              [thread["turns"], thread["environments"], reply["instructionSources"], reply["runtimeWorkspaceRoots"]]
                .allSatisfy({ ($0 as? [Any])?.isEmpty == true }),
              [thread, reply].allSatisfy({ $0["model"] as? String == model && $0["modelProvider"] as? String == "openai"
                  && $0["reasoningEffort"] as? String == effort && $0["cwd"] as? String == cwd }),
              reply["approvalPolicy"] as? String == "never", let sandbox = reply["sandbox"] as? Object,
              sandbox["type"] as? String == "readOnly", boolean(sandbox["networkAccess"], is: false)
        else { throw Failure.incompatible }
        return id
    }

    private static func turn(_ server: CodexAppServer, thread: String, prompt: String,
                             schema: Data, model: String, effort: String, followUp: CodexGroupFollowUp?,
                             cancellation: Progress, seen: inout Set<String>) throws -> String {
        var answers: [String: String] = [:]
        var responding = Set<String>()
        // Both answers and errors can precede the turn/start acknowledgement. Match both IDs before acting.
        var earlyFailures = Set<String>()
        var activeTurn: String?
        server.onNotification = { method, params in
            try checkNotification(method, params)
            guard params["threadId"] as? String == thread else { return }
            if let turn = params["turn"] as? Object, let id = turn["id"] as? String,
               method == "turn/completed" || (method == "turn/started" && containsAnswer(turn)) {
                responding.insert(id)
            }
            guard let turn = params["turnId"] as? String else { return }
            if method == "error", boolean(params["willRetry"], is: false) {
                if turn == activeTurn { throw Failure.unavailable }
                if activeTurn == nil { earlyFailures.insert(turn) }
            } else if method == "item/agentMessage/delta" {
                responding.insert(turn)
            } else if method == "rawResponseItem/completed", let item = params["item"] as? Object,
                      item["type"] as? String == "agent_message"
                        || (item["type"] as? String == "message" && item["role"] as? String == "assistant") {
                responding.insert(turn)
            } else if let item = params["item"] as? Object, item["type"] as? String == "agentMessage" {
                if method == "item/completed" || !(item["text"] as? String ?? "").isEmpty { responding.insert(turn) }
                if method == "item/completed", let text = finalText(item) { answers[turn] = text }
            }
        }
        let started = try server.request("turn/start", [
            "threadId": thread, "model": model, "effort": effort, "environments": [], "runtimeWorkspaceRoots": [],
            "input": [["type": "text", "text": prompt]], "outputSchema": try JSONSerialization.jsonObject(with: schema)
        ])
        guard let turn = started["turn"] as? Object, let id = turn["id"] as? String, !id.isEmpty,
              seen.insert(id).inserted else { throw Failure.invalid }
        try checkItems(turn)
        activeTurn = id
        guard !earlyFailures.contains(id) else { throw Failure.unavailable }
        let canSteer = turn["status"] as? String == "inProgress" && !containsAnswer(turn)
        var remaining = followUp?.maximumSupplements ?? 0
        func checkFollowUp() throws {
            guard let followUp, remaining > 0, !responding.contains(id), followUp.takeNotification() else { return }
            try server.drainNotifications(thread: thread, turn: id)
            guard !responding.contains(id) else { return }
            let text: String?
            do { text = try GroupHostInput.wait(cancellation, followUp.prepare) }
            catch { throw PreparationError(cause: error) }
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            guard text.utf8.count <= 64_000 else { throw Failure.invalid }
            // The original answer may have arrived while the app prepared its queued messages.
            try server.drainNotifications(thread: thread, turn: id)
            if !responding.contains(id) {
                do {
                    let receipt = try server.request("turn/steer", [
                        "threadId": thread, "expectedTurnId": id, "input": [["type": "text", "text": text]]
                    ])
                    guard receipt["turnId"] as? String == id,
                          receipt["threadId"] == nil || receipt["threadId"] as? String == thread,
                          !responding.contains(id) else { throw Failure.incompatible }
                    remaining -= 1
                    return
                } catch is CodexAppServer.SteerRejected {
                    // Only an explicit admission rejection is safe to return to the app's queue.
                }
            }
            remaining = 0
            do { try GroupHostInput.wait(cancellation, followUp.rejected) }
            catch { throw PreparationError(cause: error) }
        }
        func waitForSupplement() throws -> Int32? {
            try checkFollowUp()
            // Never poll an undrainable signal once the answer has started.
            return remaining > 0 && !responding.contains(id) ? followUp?.wakeDescriptor : nil
        }
        let finished: Object
        if let followUp, canSteer, remaining > 0, !responding.contains(id) {
            finished = try followUp.withWakeSignal {
                try server.waitForTurn(thread: thread, turn: id, whileWaiting: waitForSupplement) { nil }
            }
        } else {
            finished = try server.waitForTurn(thread: thread, turn: id) { nil }
        }
        guard finished["status"] as? String == "completed",
              let text = (finished["items"] as? [Object])?.compactMap(finalText).last ?? answers[id],
              text.utf8.count <= 16_384, let value = GroupArrangement.hostObject(Data(text.utf8)),
              GroupArrangement.hostAnswer(value, memberCount: Int.max, schema: schema) != nil else { throw Failure.invalid }
        let output = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        guard output.count <= 64_000 else { throw Failure.invalid }
        return String(decoding: output, as: UTF8.self)
    }

    // Never accept a plausible answer following a tool call, including notifications without a request ID.
    private static func checkNotification(_ method: String, _ params: Object) throws {
        switch method {
        case "item/started", "item/completed":
            guard let item = params["item"] as? Object, safeItem(item) else { throw Failure.incompatible }
        case "turn/started", "turn/completed":
            guard let turn = params["turn"] as? Object else { throw Failure.incompatible }
            try checkItems(turn)
        case "rawResponseItem/completed":
            guard let item = params["item"] as? Object, let type = item["type"] as? String,
                  ["message", "agent_message", "reasoning"].contains(type) else { throw Failure.incompatible }
        case "item/agentMessage/delta", "item/reasoning/summaryTextDelta", "item/reasoning/summaryPartAdded",
             "item/reasoning/textDelta": break
        case "model/rerouted", "turn/diff/updated", "thread/environment/connected", "thread/project/updated":
            throw Failure.incompatible
        default:
            if ["item/", "hook/", "command/", "tool/"].contains(where: method.hasPrefix) { throw Failure.incompatible }
        }
    }

    private static func checkItems(_ turn: Object) throws {
        guard turn["items"] == nil || (turn["items"] as? [Object])?.allSatisfy(safeItem) == true
        else { throw Failure.incompatible }
    }

    private static func containsAnswer(_ turn: Object) -> Bool {
        (turn["items"] as? [Object])?.contains { $0["type"] as? String == "agentMessage" } == true
    }

    private static func safeItem(_ item: Object) -> Bool {
        guard let kind = item["type"] as? String else { return false }
        return kind == "userMessage" || kind == "reasoning" || kind == "agentMessage"
    }

    private static func finalText(_ item: Object) -> String? {
        guard item["type"] as? String == "agentMessage", item["phase"] == nil || item["phase"] is NSNull
                || item["phase"] as? String == "final_answer" else { return nil }
        return item["text"] as? String
    }

    private static func boolean(_ value: Any?, is expected: Bool) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
        return number.boolValue == expected
    }
}

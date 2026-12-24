import ConcertinoCore
import Foundation

/// Only the originating stdio client receives this form. No local dialog, polling
/// file, or tool argument is accepted as a substitute for its JSON-RPC response.
final class ReviewElicitation: @unchecked Sendable {
    typealias Object = [String: Any]

    static func supportsForms(_ parameters: Object, negotiated: String?) -> Bool {
        guard let version = negotiated,
              ["2025-06-18", "2025-11-25"].contains(version),
              let capabilities = parameters["capabilities"] as? Object,
              let modes = capabilities["elicitation"] as? Object else { return false }
        return modes.isEmpty || modes["form"] is Object
    }

    enum Failure: LocalizedError {
        case closed, unavailable, timedOut
        var errorDescription: String? {
            switch self {
            case .closed: return "Review not approved. No message sent. Do not retry or use a different tool."
            case .unavailable: return "This client cannot show a review form. Nothing was sent. Ask in this chat and wait for a new user request."
            case .timedOut: return "Review approval expired. No message sent. Do not retry or use a different tool."
            }
        }
    }

    final class Question: @unchecked Sendable {
        let id = "review-" + UUID().uuidString
        let parent: AnyHashable
        private let lock = NSLock()
        private let signal = DispatchSemaphore(value: 0)
        private var result: Result<Void, Failure>?
        private var expected: String?

        init(parent: AnyHashable) { self.parent = parent }

        func finish(_ response: Object?) {
            lock.withLock {
                guard result == nil else { return }
                let reply = response?["result"] as? Object
                let choice = reply?["content"] as? Object
                if response?["error"] != nil {
                    result = .failure(.unavailable)
                } else if let expected, reply?["action"] as? String == "accept",
                          choice?["decision"] as? String == expected {
                    result = .success(())
                } else {
                    result = .failure(.closed)
                }
                signal.signal()
            }
        }

        func ask(source: Agent, path: String, scope: String, write: (Object) -> Void,
                 timeout: TimeInterval = 45, heartbeat: (() -> Void)? = nil) throws {
            let defaults = SessionLinks.preferences
            let lang = defaults.string(forKey: "interfaceLanguage").flatMap(AppLanguage.init(rawValue:)) ?? .english
            let target: Agent = source == .codex ? .antigravity : .codex
            let approve = lang.text("Approve once")
            let message = [
                lang.text("Ask %@ to review this task?", target.name),
                "\(source.name) → \(target.name) · \(displayPath(path))",
                lang.text("This sends the scope below and uses %@’s quota.", target.name),
                "", scope
            ].joined(separator: "\n")
            try ask(message: message, title: lang.text("Review request"), reject: lang.text("Skip"), approve: approve,
                    write: write, timeout: timeout, heartbeat: heartbeat)
        }

        func ask(message: String, title: String, reject: String, approve: String, write: (Object) -> Void,
                 timeout: TimeInterval = 45, heartbeat: (() -> Void)? = nil) throws {
            let decision: Object = ["type": "string", "title": title, "enum": [reject, approve]]
            let schema: Object = ["type": "object", "properties": ["decision": decision], "required": ["decision"]]
            try lock.withLock {
                guard result == nil else { throw Failure.closed }
                expected = approve
            }
            // Omitted mode means form in both MCP 2025-06-18 and 2025-11-25.
            write(["jsonrpc": "2.0", "method": "elicitation/create", "id": id,
                   "params": ["message": message, "requestedSchema": schema] as Object])
            let deadline = DispatchTime.now() + timeout
            while signal.wait(timeout: min(deadline, .now() + 3)) == .timedOut {
                if .now() >= deadline {
                    finish(nil)
                    write(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": id]])
                    throw Failure.timedOut
                }
                heartbeat?()
            }
            try lock.withLock {
                guard let result else { throw Failure.closed }
                try result.get()
            }
        }
    }

    private let lock = NSLock()
    private var pending: [String: Question] = [:]

    func register(parent: Any) -> Question? {
        guard parent is String || parent is Int, let key = parent as? AnyHashable else { return nil }
        return lock.withLock {
            guard !pending.values.contains(where: { $0.parent == key }) else { return nil }
            let question = Question(parent: key)
            pending[question.id] = question
            return question
        }
    }

    func remove(_ question: Question?) {
        guard let question else { return }
        lock.withLock { pending[question.id] = nil }
    }

    func receive(_ frame: Object) -> Bool {
        guard frame["jsonrpc"] as? String == "2.0" else { return false }
        if frame["method"] == nil, let id = frame["id"] as? String, id.hasPrefix("review-") {
            lock.withLock { pending[id] }?.finish(frame)
            return true
        }
        if frame["method"] as? String == "notifications/cancelled",
           let params = frame["params"] as? Object, let parent = params["requestId"] as? AnyHashable {
            lock.withLock { pending.values.first { $0.parent == parent } }?.finish(nil)
            return true
        }
        return false
    }

    func close() {
        lock.withLock { Array(pending.values) }.forEach { $0.finish(nil) }
    }
}

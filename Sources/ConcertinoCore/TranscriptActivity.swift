import CryptoKit
import Foundation

/// Optional presentation data for the local reader. Keys are the *existing* IDs
/// of the next message. No synthetic turns enter search, sync, quotes or replies.
public struct TranscriptActivity: Sendable {
    public struct Step: Sendable, Equatable {
        public internal(set) var model: RecordedReplySettings?
        public internal(set) var thought = false
        public internal(set) var thoughtMilliseconds: Int?
        public internal(set) var compacted = false
        public internal(set) var files = 0
        public internal(set) var searches = 0
        public internal(set) var listings = 0
        public internal(set) var commands = 0
        public internal(set) var pictures: [MessageAttachment] = []

        public var isEmpty: Bool {
            model == nil && !thought && !compacted && files == 0 && searches == 0
                && listings == 0 && commands == 0 && pictures.isEmpty
        }

        var byteCost: Int {
            (model?.model?.utf8.count ?? 0) + (model?.title?.utf8.count ?? 0) +
                (model?.effort?.utf8.count ?? 0) + pictures.count * (MemoryLayout<MessageAttachment>.stride + 128)
        }
    }

    public internal(set) var before: [Int: Step] = [:]
    public internal(set) var trailing = Step()
    var byteCost: Int {
        before.values.reduce(trailing.byteCost + before.capacity * (MemoryLayout<Step>.stride + 16)) {
            $0 + $1.byteCost
        }
    }

    init() {}

    init(replyModels: [Int: RecordedReplySettings], messages: [Message]) {
        for message in messages where !message.isUser {
            guard let model = replyModels[message.id], model.model != nil else { continue }
            before[message.id] = Step(model: model)
        }
    }

    /// Keep a model on the first loaded reply, including when the reader
    /// starts in the middle of a long transcript. Don't repeat it on each row.
    public func step(before index: Int, in messages: ArraySlice<Message>) -> Step? {
        guard messages.indices.contains(index), var step = before[messages[index].id] else { return nil }
        if let model = step.model, let prior = messages[..<index].last(where: { !$0.isUser }),
           let previous = before[prior.id]?.model, previous.model == model.model,
           previous.title == model.title, previous.effort == model.effort {
            step.model = nil
        }
        return step.isEmpty ? nil : step
    }
}

/// Decode display events alongside the ordinary streaming reader. Retain only
/// counts, validated model metadata and file offsets for actual image blocks.
final class CodexActivityReader {
    private enum Action { case read, search, list, command }
    private var pending: [String: Action] = [:]
    private var fallback: [String: Action] = [:]
    private var finished = Set<String>()
    private var currentTurn: String?
    private var hasExplicitStart = false
    private var closedTurns = Set<String>()
    private var model: RecordedReplySettings?
    private var lastImages: (item: Bool, emptyText: Bool, digests: [SHA256.Digest])?
    private var activity = TranscriptActivity()
    var hasPending: Bool { !pending.isEmpty }
    func finish() -> TranscriptActivity {
        flushResults()
        return activity
    }

    func belongsToTurn(_ id: String?) -> Bool {
        guard let id else { return true }
        return !closedTurns.contains(id) && (currentTurn == nil || currentTurn == id)
    }

    func message(_ message: Message) {
        flushResults()
        if !message.isUser { activity.trailing.model = model }
        if !activity.trailing.isEmpty {
            activity.before[message.id] = activity.trailing
            activity.trailing = .init()
        }
    }

    static let imageLimit = 32

    func pictures(_ urls: [String], fromItem: Bool, emptyText: Bool, duplicateOf previous: Message?,
                  source: @autoclosure () -> MessageAttachment.Record) {
        let old = lastImages
        lastImages = nil
        let indices = urls.indices.prefix(Self.imageLimit).filter {
            urls[$0].utf8.count <= 20 * 1024 * 1024 && urls[$0].prefix(11).lowercased() == "data:image/"
        }
        guard !indices.isEmpty else { return }
        // An image-only event has no message ID to deduplicate against. Only
        // fold adjacent mirrors from opposite channels, never repeated uploads.
        let digests = indices.map { SHA256.hash(data: Data(urls[$0].utf8)) }
        if let old, old.item != fromItem, old.emptyText || emptyText, old.digests == digests { return }
        lastImages = (fromItem, emptyText, digests)
        let record = source()
        let images = indices.map { MessageAttachment(name: nil, isImage: true, record: record, imageIndex: $0) }
        if let previous {
            activity.before[previous.id, default: .init()].pictures = images
        } else {
            activity.trailing.pictures.append(contentsOf: images.prefix(Self.imageLimit - activity.trailing.pictures.count))
        }
    }

    func compacted() { activity.trailing.compacted = true }
    func thought() { activity.trailing.thought = true }

    private func begin(_ turn: String?) {
        flushResults()
        lastImages = nil
        if let currentTurn, currentTurn != turn { closedTurns.insert(currentTurn) }
        currentTurn = turn
        hasExplicitStart = false
        model = nil
        pending.removeAll(keepingCapacity: true)
        finished.removeAll(keepingCapacity: true)
    }

    func read(_ object: NSDictionary) {
        guard let origin = object["type"] as? String else { return }
        if origin == "compacted" { compacted(); return }
        guard let payload = object["payload"] as? NSDictionary else { return }
        let turn = valid(payload["turn_id"] as? String)
        if let turn, closedTurns.contains(turn) { return }
        if origin == "turn_context" {
            if let turn, currentTurn != turn {
                // An explicit start takes precedence over a late context
                // from a previous client turn. Older logs have no starts.
                guard !hasExplicitStart || currentTurn == nil else { return }
                begin(turn)
            }
            let context = RecordedReplySettings(codexContext: payload)
            model = context.model == nil ? nil : context
            return
        }
        guard let type = payload["type"] as? String else { return }
        if origin == "event_msg", type == "task_started" {
            if turn == nil || turn != currentTurn { begin(turn) }
            hasExplicitStart = true
            return
        }
        guard belongsToTurn(turn) else { return }
        let call = payload["call_id"] as? String
        if origin == "response_item" {
            switch type {
            case "reasoning": thought()
            case "function_call", "custom_tool_call":
                guard let id = valid(call), pending.count + fallback.count < 512, !finished.contains(id),
                      let name = payload["name"] as? String else { return }
                switch name {
                case "read_file": pending[id] = .read
                case "list_dir", "list_files": pending[id] = .list
                case "grep_files", "search_files": pending[id] = .search
                case "shell", "shell_command", "exec_command": pending[id] = .command
                default: break
                }
            case "function_call_output", "custom_tool_call_output":
                result(call, denied: Self.rejected(payload))
            default: break
            }
            return
        }
        guard origin == "event_msg" else { return }
        switch type {
        case "turn_aborted", "task_complete": begin(nil)
        case "context_compacted": compacted()
        case "agent_reasoning": thought()
        case "exec_command_end": complete(payload, id: call)
        case "item_completed":
            guard let item = payload["item"] as? NSDictionary, let kind = item["type"] as? String else { return }
            switch kind {
            case "CommandExecution", "commandExecution", "command_execution": complete(item, id: item["id"] as? String)
            case "ContextCompaction", "contextCompaction", "context_compaction": compacted()
            case "Reasoning", "reasoning":
                if let id = valid(item["id"] as? String), finished.count < 4096,
                   !finished.insert(id).inserted { return }
                thought()
                // A whole turn's duration includes tools and generation. Only
                // an explicit duration for this reasoning item is meaningful.
                if let number = (item["durationMs"] ?? item["duration_ms"]) as? NSNumber,
                   CFGetTypeID(number) != CFBooleanGetTypeID(), let ms = number as? Int,
                   (1...86_400_000).contains(ms) {
                    activity.trailing.thoughtMilliseconds = (activity.trailing.thoughtMilliseconds ?? 0) + ms
                }
            default: break
            }
        default: break
        }
    }

    private func valid(_ id: String?) -> String? {
        guard let id, !id.isEmpty, id.utf8.count <= 256 else { return nil }
        return id
    }

    private static func rejected(_ payload: NSDictionary) -> Bool {
        if let status = payload["status"] as? String,
           ["declined", "denied", "cancelled", "canceled", "rejected", "pending", "inprogress",
            "in_progress", "not_started", "notstarted"].contains(status.lowercased()) {
            return true
        }
        guard let output = payload["output"] as? String else { return false }
        let start = output.prefix(128).lowercased()
        return ["rejected", "user rejected", "approval denied", "execution rejected", "aborted"].contains {
            start.hasPrefix($0)
        }
    }

    private func count(_ action: Action) {
        switch action {
        case .read: activity.trailing.files += 1
        case .search: activity.trailing.searches += 1
        case .list: activity.trailing.listings += 1
        case .command: activity.trailing.commands += 1
        }
    }

    private func result(_ id: String?, denied: Bool) {
        guard let id = valid(id), let action = pending.removeValue(forKey: id), finished.count < 4096 else { return }
        if denied { finished.insert(id) }
        else { fallback[id] = action }
    }

    // Some clients write the generic shell output before the parsed actions.
    // Prefer the latter even in that order and count each call only once.
    private func flushResults() {
        guard !fallback.isEmpty else { return }
        for (id, action) in fallback where finished.insert(id).inserted { count(action) }
        fallback.removeAll(keepingCapacity: true)
    }

    private func complete(_ item: NSDictionary, id: String?) {
        if let id = valid(id) {
            pending.removeValue(forKey: id)
            fallback.removeValue(forKey: id)
            guard finished.count < 4096, finished.insert(id).inserted else { return }
        }
        guard !Self.rejected(item) else { return }
        // A failed shell command ran, but does not prove that a file
        // was read successfully, even when the command was parsed as read.
        if (item["status"] as? String)?.lowercased() == "failed"
            || (item["exit_code"] as? Int ?? item["exitCode"] as? Int ?? 0) != 0 {
            count(.command)
            return
        }
        let actions = item["commandActions"] ?? item["command_actions"] ?? item["parsed_cmd"]
        guard let actions = actions as? [NSDictionary], !actions.isEmpty else { count(.command); return }
        for action in actions {
            switch action["type"] as? String {
            case "read": count(.read)
            case "listFiles", "list_files": count(.list)
            case "search": count(.search)
            default: count(.command)
            }
        }
    }
}

extension RecordedReplySettings {
    init(codexContext payload: NSDictionary, startMode: String? = nil) {
        let collaboration = payload["collaboration_mode"] as? NSDictionary
        let settings = collaboration?["settings"] as? NSDictionary
        self.init(model: payload["model"] as? String ?? settings?["model"] as? String,
                  effort: payload["effort"] as? String ?? payload["reasoning_effort"] as? String
                    ?? settings?["reasoning_effort"] as? String,
                  mode: collaboration?["mode"] as? String ?? payload["collaboration_mode_kind"] as? String ?? startMode,
                  speed: payload["service_tier"] as? String ?? settings?["service_tier"] as? String)
    }
}

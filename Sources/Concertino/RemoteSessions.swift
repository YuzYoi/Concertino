import Combine
import ConcertinoCore
import CryptoKit
import Foundation

// Reserve space for six-byte JSON escapes and line metadata in a 512 KiB frame.
private let remoteMessageBytes = 72 * 1024

extension RemoteRoom {
    // Bound the work even for a message with long runs of combining marks.
    static func excerpt(_ text: String) -> String? {
        let head = String(text.unicodeScalars.prefix(192))
        let line = head.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !line.isEmpty, !line.unicodeScalars.contains(where: {
            $0.value < 32 || (0x7f...0x9f).contains($0.value) ||
            (0x202a...0x202e).contains($0.value) || (0x2066...0x2069).contains($0.value)
        }) else { return nil }
        return String(line.prefix(80))
    }
}

private struct RemotePreview: Sendable {
    let session: Session
    let version: TranscriptVersion
    let text: String
    let read = ContinuousClock.now
}

// Length framing keeps opaque handles distinct even for file names containing
// separators. A handle is a lookup key, never proof of permission.
private func remoteSessionKey(_ fields: String...) -> String {
    var hash = SHA256()
    for field in fields {
        hash.update(data: Data("\(field.utf8.count):".utf8))
        hash.update(data: Data(field.utf8))
    }
    let digits = Array("0123456789abcdef".utf8)
    return "s" + String(decoding: hash.finalize().flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
}

/// Read outside the UI actor. Retain at most one bounded snapshot, and never
/// return settings, assignments or native transcript locations over the wire.
private actor RemoteTranscript {
    private var cached: TranscriptSnapshot?

    func verify(_ session: Session) throws {
        try Task.checkCancellation()
        if session.agent == .codex {
            try session.verifyCodexTranscriptIdentity()
        } else {
            _ = try snapshot(for: session)
        }
    }

    private func snapshot(for session: Session) throws -> TranscriptSnapshot {
        try Task.checkCancellation()
        let snapshot = try TranscriptSnapshot.load(session, cached: cached)
        try Task.checkCancellation()
        cached = snapshot.byteCost <= 16 * 1024 * 1024 ? snapshot : nil
        return snapshot
    }

    func current(_ candidates: [String: RemotePreview]) -> [String: RemotePreview] {
        candidates.filter { !Task.isCancelled && TranscriptVersion($0.value.session) == $0.value.version }
    }

    func page(_ session: Session, room: String, before: String?, known: String?,
              active: Bool, me: String) throws -> (RemoteReply, RemotePreview?) {
        let version = before == nil ? TranscriptVersion(session) : nil
        let snapshot = try snapshot(for: session)
        let reply = try Self.render(snapshot.messages, session: session, room: room, before: before,
                                    known: known, active: active, me: me)
        // Native input records can also contain generated routing instructions.
        // Never substitute an earlier answer for an input, or disclose the
        // beginning of a long answer when this page only showed its suffix.
        guard let version, let last = snapshot.messages.last(where: { !$0.isDelegatedTask && !$0.displayText.isEmpty }),
              !last.isUser, last.displayText.utf8.count <= remoteMessageBytes,
              let text = RemoteRoom.excerpt(last.displayText) else { return (reply, nil) }
        return (reply, RemotePreview(session: session, version: version, text: text))
    }

    // A continuation points to a byte boundary in one specific visible line.
    // Appending newer messages is safe. Rewriting the anchor invalidates it.
    static func render(_ messages: [Message], session: Session, room: String, before: String?,
                       known: String?, active: Bool, me: String) throws -> RemoteReply {
        func cursor(_ index: Int, _ end: Int) -> String {
            let line = messages[index]
            let position = "\(index).\(end)"
            let check = remoteSessionKey(room, position, String(line.id), String(line.isUser), line.displayText)
            return position + "." + check
        }
        var index = messages.count - 1
        var endOffset: Int?
        if let before {
            guard before.utf8.count <= 112 else { throw RemoteProblem.invalid }
            let parts = before.split(separator: ".")
            guard parts.count == 3, let i = Int(parts[0]), let end = Int(parts[1]),
                  messages.indices.contains(i), !messages[i].isDelegatedTask,
                  end > 0, end <= messages[i].displayText.utf8.count,
                  cursor(i, end) == before else { throw RemoteProblem.stale }
            index = i
            endOffset = end
        }

        var remaining = remoteMessageBytes
        var lines = [RemotePage.Line]()
        var older: String?
        while index >= 0 {
            try Task.checkCancellation()
            let message = messages[index]
            if message.isDelegatedTask || message.displayText.isEmpty { index -= 1; continue }
            let bytes = message.displayText.utf8
            let end = endOffset ?? bytes.count
            // Keep ordinary messages intact. Split a single oversized message
            // only on an otherwise empty page.
            if lines.count == 64 || (!lines.isEmpty && end > remaining) {
                older = cursor(index, end)
                break
            }
            var start = max(0, end - remaining)
            var lower = bytes.index(bytes.startIndex, offsetBy: start)
            while lower < bytes.endIndex, bytes[lower] & 0xc0 == 0x80 {
                lower = bytes.index(after: lower)
                start += 1
            }
            let upper = bytes.index(bytes.startIndex, offsetBy: end)
            guard upper == bytes.endIndex || bytes[upper] & 0xc0 != 0x80 else { throw RemoteProblem.stale }
            let text = String(decoding: bytes[lower..<upper], as: UTF8.self)
            let id = remoteSessionKey(room, String(message.id), String(index), String(start))
            lines.append(.init(id: id, name: message.isUser ? me : session.agent.name, fromMe: message.isUser,
                               text: text, date: message.timestamp, proposal: false))
            if start > 0 {
                older = cursor(index, start)
                break
            }
            remaining -= end
            index -= 1
            endOffset = nil
        }
        lines.reverse()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let version = remoteSessionKey(room, before ?? "", older ?? "", String(active),
                                       String(decoding: try encoder.encode(lines), as: UTF8.self))
        if version == known { return .unchanged }
        let page = RemotePage(version: version, messages: lines, older: older, members: [], active: active)
        let result = RemoteReply.page(page)
        _ = try RemoteWire.encode(result)
        return result
    }
}

@MainActor final class RemoteSessions {
    private struct Target {
        let session: Session
        let group: String
        let path: String?
        let creationKey: String?

        var handle: String {
            if let creationKey { return remoteSessionKey("new", creationKey) }
            return remoteSessionKey("room", session.id, session.sourceFile.path, group, path ?? "",
                                    session.projectID ?? "", session.codexProjectID ?? "")
        }
    }

    private struct Section {
        let group: String
        let name: String
        let rows: [Session]
        let creation: [Target]
        var position = 0
        var rooms = [RemoteRoom]()
    }

    private let driver: GroupTurnDriver
    private let customOutbox: ConversationOutbox?
    private var reader = RemoteTranscript()
    private var listed = [String: Target]()
    private var previews = [String: RemotePreview]()
    private var created = [(String, Target)]()
    private weak var owner: AppStore?
    private var generation = -1
    @Published private var epoch = 0

    convenience init() { self.init(driver: GroupTurnDriver(), outbox: nil) }

    init(driver: GroupTurnDriver, outbox: ConversationOutbox?) {
        self.driver = driver
        customOutbox = outbox
    }

    func reset() {
        epoch &+= 1
        listed.removeAll()
        previews.removeAll()
        created.removeAll()
        generation = -1
        owner = nil
        reader = RemoteTranscript()
    }

    private func original(_ source: Session, group: String, store: AppStore) -> Target {
        // A sidebar organization can move or merge folders without changing
        // the client's actual working directory. Never send to a display alias.
        let paths = source.roots.compactMap { root -> String? in
            guard !group.isEmpty, store.tree.group[root] == group,
                  store.projectsByPath[root]?.agents.contains(source.agent) == true,
                  let directory = source.replyDirectory(in: root),
                  directory == root || directory.hasPrefix(root == "/" ? "/" : root + "/"),
                  source.supportsOriginalDesktop(in: directory) else { return nil }
            return directory
        }
        return Target(session: source, group: group, path: paths.count == 1 ? paths[0] : nil, creationKey: nil)
    }

    private func newTargets(_ group: String, store: AppStore) -> [Target] {
        let enabled = store.workspace.enabledAgents
        return (store.tree.sources[group] ?? []).flatMap { path -> [Target] in
            guard let project = store.projectsByPath[path], store.pendingConnections[path] == nil else { return [] }
            var choices = ProjectConversation.references(in: project, enabled: enabled,
                codexIDs: store.library.codexProjectIDs[path], connection: store.desktopConnections[path])
            // The Library window may never have opened. An unambiguous desktop
            // registration can be offered, but the send must verify it live.
            if enabled.contains(.antigravity), project.agents.contains(.antigravity),
               store.desktopConnections[path] == nil {
                let candidates = project.sessions.filter { $0.isAntigravityDesktop && $0.supportsOriginalDesktop(in: path) }
                if Set(candidates.compactMap(\.projectID)).count == 1, let source = candidates.first {
                    choices.append(ProjectConversation(path: path, reference: source))
                }
            }
            return choices.map { Target(session: $0.reference, group: group, path: path, creationKey: $0.draftKey(in: store)) }
        }
    }

    private func title(_ value: String) -> String {
        let line = value.prefix(160).prefix { !$0.isNewline }
        if line.hasPrefix("/") || line.hasPrefix("file://") { return (String(line) as NSString).lastPathComponent }
        return String(line)
    }

    func spaces(in store: AppStore) async -> [RemoteLibrary.Space] {
        guard !Task.isCancelled else { return [] }
        if owner !== store || generation != store.sourceGeneration {
            reset()
            owner = store
            generation = store.sourceGeneration
        }
        // Only this device's previously opened rooms may have a summary. A
        // directory refresh checks file revisions off the UI actor, never logs.
        if !previews.isEmpty {
            let start = epoch
            let eligible = previews.filter { id, item in
                listed[id] != nil && (try? resolve(id, store: store).session) == item.session
            }
            let checked = await reader.current(eligible)
            guard !Task.isCancelled, epoch == start, owner === store, generation == store.sourceGeneration else { return [] }
            previews = checked
        }
        let enabled = store.workspace.enabledAgents
        let lang = store.language
        var sections = [Section]()
        for project in store.tree.projects {
            let group = project.path
            let rows = store.visibleSessions(for: .project(group))
            let choices = newTargets(group, store: store)
            if !rows.isEmpty || !choices.isEmpty {
                sections.append(.init(group: group, name: title(store.tree.label(group)), rows: rows, creation: choices))
            }
        }
        let standalone = store.visibleSessions(for: .chats)
        if !standalone.isEmpty {
            sections.append(.init(group: "", name: lang.text("Standalone"), rows: standalone, creation: []))
        }
        // Share the frame with group rooms. Round-robin prevents one large
        // project from displacing recent sessions in the other folders.
        var budget = 320 * 1024
        func cost(_ text: String) -> Int {
            text.utf8.reduce(0) { $0 + ($1 < 32 ? 6 : $1 == 34 || $1 == 47 || $1 == 92 ? 2 : 1) }
        }
        var result = [String: Target]()
        var more = true
        filling: while more && budget >= 210 {
            more = false
            for i in sections.indices {
                let group = sections[i].group
                let target: Target
                let position = sections[i].position
                if position < sections[i].creation.count {
                    target = sections[i].creation[position]
                } else {
                    let index = position - sections[i].creation.count
                    guard index < sections[i].rows.count else { continue }
                    target = original(sections[i].rows[index], group: group, store: store)
                }
                sections[i].position += 1
                more = true
                let source = target.session
                guard enabled.contains(source.agent), store.sessionsByID[source.id]?.sourceFile == source.sourceFile else { continue }
                let id = target.handle
                guard result[id] == nil else { continue }
                let new = target.creationKey != nil
                var label = new ? source.agent.name : source.displayTitle(in: lang)
                if new, let root = target.path, (store.tree.sources[group]?.count ?? 0) > 1 {
                    let folder = (root as NSString).lastPathComponent
                    if !folder.isEmpty, folder != "/" { label += " · " + folder }
                }
                let name = title(label)
                let preview = previews[id].flatMap { $0.session == source ? $0.text : nil }
                let bytes = 210 + cost(name) + (sections[i].rooms.isEmpty ? 148 + cost(sections[i].name) : 0)
                    + (new ? 0 : 15) + (preview.map { 13 + cost($0) } ?? 0)
                guard budget >= bytes else { break filling }
                budget -= bytes
                result[id] = target
                sections[i].rooms.append(RemoteRoom(id: id, title: name, kind: source.agent == .codex ? .codex : .antigravity,
                                                     updated: new ? nil : source.updated, writable: target.path != nil, newChat: new,
                                                     preview: preview, active: new ? nil : busy(target, store: store)))
            }
        }
        listed = result
        previews = previews.filter { result[$0.key]?.session == $0.value.session }
        return sections.compactMap { section in
            guard !section.rooms.isEmpty else { return nil }
            return .init(id: remoteSessionKey("space", section.group), title: section.name, group: false, rooms: section.rooms)
        }
    }

    private func resolve(_ id: String, store: AppStore) throws -> Target {
        guard owner === store, generation == store.sourceGeneration else { throw RemoteProblem.stale }
        guard id.utf8.count == 65, id.first == "s" else { throw RemoteProblem.notFound }
        let issued = created.first { $0.0 == id }?.1
        guard let target = listed[id] ?? issued else { throw RemoteProblem.notFound }
        let saved = target.session
        guard store.workspace.enabledAgents.contains(saved.agent),
              let live = store.sessionsByID[saved.id], live.sourceFile == saved.sourceFile,
              live.agent == saved.agent, live.projectID == saved.projectID,
              live.codexProjectID == saved.codexProjectID, live.roots == saved.roots else { throw RemoteProblem.stale }
        if let key = target.creationKey, let path = target.path {
            let project = ProjectConversation(path: path, reference: live)
            guard store.tree.group[path] == target.group, project.draftKey(in: store) == key,
                  live.hasSameDesktopSource(as: saved, in: path) else { throw RemoteProblem.stale }
            return Target(session: live, group: target.group, path: path, creationKey: key)
        }
        let route: Route = target.group.isEmpty ? .chats : .project(target.group)
        // A Mac list search may exclude the result of this device's own send.
        // Keep that authenticated receipt usable while the exact project and
        // session are still in the catalog. All other rooms obey the filter.
        let rows = issued == nil ? store.visibleSessions(for: route) : store.tree.byPath[target.group]?.sessions ?? []
        guard rows.contains(where: { $0.id == live.id && $0.sourceFile == live.sourceFile })
        else { throw RemoteProblem.stale }
        let current = original(live, group: target.group, store: store)
        guard current.handle == id else { throw RemoteProblem.stale }
        return current
    }

    private func busy(_ target: Target, store: AppStore) -> Bool {
        let box = customOutbox ?? store.conversationOutbox
        let source = target.session
        let key = target.creationKey ?? source.id
        return store.movingCodexID == source.id || store.ensemble.owns(source.id) || box.busy(key) ||
            store.agentLoops.contains { $0.phase.isActive && $0.targetURI == source.link.absoluteString }
    }

    func page(_ id: String, before: String?, known: String?, store: AppStore) async throws -> RemoteReply {
        let start = epoch
        let target = try resolve(id, store: store)
        let active = busy(target, store: store)
        if target.creationKey != nil {
            // The reference is a project identity, not the new chat's history.
            guard before == nil else { throw RemoteProblem.invalid }
            let version = remoteSessionKey("empty", id, String(active))
            if known == version { return .unchanged }
            return .page(.init(version: version, messages: [], older: nil, members: [], active: active))
        }
        do {
            let (result, preview) = try await reader.page(target.session, room: id, before: before, known: known,
                                                         active: active, me: store.language.text("You"))
            guard !Task.isCancelled, epoch == start else { throw RemoteProblem.interrupted }
            let live = try resolve(id, store: store)
            if before == nil {
                previews[id] = live.session == target.session && listed[id] != nil ? preview : nil
                if previews.count > 64, let oldest = previews.min(by: { $0.value.read < $1.value.read }) {
                    previews[oldest.key] = nil
                }
            }
            return result
        } catch let problem as RemoteProblem { throw problem }
        catch is CancellationError { throw RemoteProblem.interrupted }
        catch { throw RemoteProblem.failed }
    }

    func stop(room: String, id: UUID, store: AppStore) throws {
        _ = try resolve(room, store: store)
        // Neither native workflow can acknowledge cancellation of a delivered
        // request. Cancelling the observer would give a false stopped state.
        throw RemoteProblem.readOnly
    }

    func send(_ text: String, room: String, id: UUID, store: AppStore,
              authorized: @escaping @MainActor () -> Bool) async throws -> RemoteTurn {
        let start = epoch
        let generation = store.sourceGeneration
        func check() throws {
            guard !Task.isCancelled else { throw RemoteProblem.interrupted }
            guard authorized(), epoch == start, owner === store else { throw RemoteProblem.locked }
            guard store.sourceGeneration == generation else { throw RemoteProblem.stale }
            guard !store.ensemble.quitting, store.installation == nil else { throw RemoteProblem.busy }
        }
        try check()
        guard text.utf8.count <= RemoteWire.inputLimit else { throw RemoteProblem.tooLong }
        guard ConversationOutbox.validMessage(text) else { throw RemoteProblem.invalid }
        let initial = try resolve(room, store: store)
        guard let path = initial.path else { throw RemoteProblem.readOnly }
        if busy(initial, store: store) { throw RemoteProblem.busy }
        let source = initial.session
        if source.agent == .antigravity {
            await store.refreshRemoteDesktop(path)
            try check()
            guard let native = source.projectID, store.pendingConnections[path] == nil,
                  store.desktopConnections[path] == .connected(native) else { throw RemoteProblem.offline }
        }
        if store.canCollaborate {
            await store.refreshAgentLoops()
            try check()
        }
        let limited = await GroupQuota.blocked(source, store: store)
        try check()
        guard !limited else { throw RemoteProblem.limited }
        if source.agent == .codex || initial.creationKey == nil {
            do { try await reader.verify(source) }
            catch is CancellationError { throw RemoteProblem.interrupted }
            catch { throw RemoteProblem.stale }
            try check()
        }
        let current = try resolve(room, store: store)
        guard current.session.sourceFile == source.sourceFile, current.session.id == source.id,
              current.path == path, current.session.supportsOriginalDesktop(in: path)
        else { throw RemoteProblem.stale }
        guard !busy(current, store: store) else { throw RemoteProblem.busy }
        if let key = current.creationKey {
            let choice = ProjectConversation(path: path, reference: current.session)
            guard choice.current(in: store), choice.draftKey(in: store) == key else { throw RemoteProblem.stale }
            let turn: ConversationTurn
            do { turn = try choice.turn(text) } catch { throw RemoteProblem.invalid }
            let box = customOutbox ?? store.conversationOutbox
            guard box.draft(key).isEmpty, box.deliveries[key] == nil else { throw RemoteProblem.busy }
            try check()
            guard box.send(turn, store: store) else { throw RemoteProblem.busy }
            // A completed native receipt can precede its catalog entry. Wait
            // on existing publications only. Never poll or resubmit the turn.
            let updates = Publishers.Merge3(box.$deliveries.map { _ in () }, store.$loading.map { _ in () },
                                            $epoch.map { _ in () })
            for await _ in updates.values {
                try check()
                guard let live = box.deliveries[key], live.turn.id == turn.id else { throw RemoteProblem.unknown }
                switch live.phase {
                case .sending, .syncing: continue
                case .received:
                    guard let session = live.projectSession(in: store) else {
                        if store.loading { continue }
                        throw RemoteProblem.unknown
                    }
                    guard store.tree.group[path] == current.group else { throw RemoteProblem.stale }
                    let result = original(session, group: current.group, store: store)
                    guard result.path == path else { throw RemoteProblem.stale }
                    let newID = result.handle
                    created.append((newID, result))
                    if created.count > 16 { created.removeFirst() }
                    box.dismiss(key)
                    return .init(id: id, room: newID, state: .completed, reply: nil, problem: nil, canStop: false)
                case .unanswered, .notSent: throw RemoteProblem.failed
                case .uncertain, .error: throw RemoteProblem.unknown
                }
            }
            throw RemoteProblem.interrupted
        }
        do {
            let answer = try await driver.send(session: current.session, directory: path, prompt: text,
                                               requestID: id, store: store)
            try check()
            _ = try resolve(room, store: store)
            store.refreshLocalRecords()
            // Large answers remain available, losslessly paged, in their room.
            let reply = answer.utf8.count <= remoteMessageBytes ? answer : nil
            return .init(id: id, room: room, state: .completed, reply: reply, problem: nil, canStop: false)
        } catch let problem as RemoteProblem { throw problem }
        catch let failure as GroupTurnFailure {
            try check()
            switch failure {
            case .busy: throw RemoteProblem.busy
            case .unavailable: throw RemoteProblem.stale
            case .connection: throw RemoteProblem.offline
            case .invalidMessage, .settings: throw RemoteProblem.invalid
            case .uncertain, .mismatch: throw RemoteProblem.unknown
            case .oversized: throw RemoteProblem.tooLong
            case .failed, .unanswered: throw RemoteProblem.failed
            }
        } catch { throw RemoteProblem.unknown }
    }
}

import Combine
import Foundation
import ConcertinoCore

/// Keep parsing and interrupted-turn recovery off the main thread. The
/// database is independent of the index and can survive a Session rescan.
private enum RoomArchive {
    static func restore(_ archive: GroupArchive) async throws -> [GroupRoom] {
        let decoder = JSONDecoder()
        var rooms: [GroupRoom] = []
        for book in try await archive.load() {
            let profile = try decoder.decode(GroupProfile.self, from: book.header)
            guard profile.id == book.id else { throw GroupIssue.storage }
            var room = GroupRoom(profile)
            var changes: [GroupArchive.Entry] = []
            for item in book.entries {
                var message = try decoder.decode(GroupMessage.self, from: item.data)
                guard item.id == message.id, room.message(item.id) == nil,
                      (message.departure == nil ? profile.contains(topic: message.topic) : message.topic == nil)
                else { throw GroupIssue.storage }
                if message.receipts.contains(where: { $0.phase.inProgress }) {
                    for i in message.receipts.indices where message.receipts[i].phase.inProgress {
                        message.receipts[i].phase = message.receipts[i].phase == .queued ? .skipped : .uncertain
                    }
                    changes.append(.init(id: item.id, data: try JSONEncoder().encode(message)))
                }
                room.append(message)
            }
            room.profile.repairMemberMotifs()
            room.profile.repairConversationMotifs()
            guard room.valid(in: rooms, restoring: true) else { throw GroupIssue.storage }
            room.revision = book.revision
            if !changes.isEmpty {
                room.revision = try await archive.commit(id: book.id, expectedRevision: book.revision,
                                                         header: book.header, entries: changes)
            }
            room.workRevision = room.revision
            rooms.append(room)
        }
        return rooms
    }

    static func encode(_ profile: GroupProfile, changes: [GroupMessage]) async throws
        -> (header: Data, entries: [GroupArchive.Entry]) {
        let encoder = JSONEncoder()
        let entries = try changes.map { GroupArchive.Entry(id: $0.id, data: try encoder.encode($0)) }
        return (try encoder.encode(profile), entries)
    }
}

@MainActor final class GroupShelf: ObservableObject {
    typealias Deliver = @MainActor (Session, String, String, UUID, ReplyOptions, AppStore) async throws -> String
    private let archive: GroupArchive
    private let onDisk: Bool
    private let deliver: Deliver
    @Published private(set) var rooms: [GroupRoom] = []
    @Published private(set) var ready = false
    @Published private(set) var issue: GroupIssue?
    @Published private(set) var locked = Set<UUID>()
    @Published private(set) var running = Set<UUID>()
    private(set) var activePlans: [UUID: UUID] = [:]
    @Published private(set) var stopping = Set<UUID>()
    private var loading = false
    private var editingRoster = false
    private weak var libraryStore: AppStore?
    private var departures: [UUID: Set<UUID>] = [:]
    private var departureTask: Task<Void, Never>?
    private var writeWaiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private var motifWrites = Set<UUID>()
    private var activeDirectories = Set<String>()
    private var drafts: [GroupDraftKey: GroupDraft] = [:]
    @Published var lastTopic: [UUID: UUID] = [:]

    init(file: URL?, deliver: Deliver? = nil) {
        onDisk = file != nil
        archive = GroupArchive(file: file, exclusive: true)
        let driver = GroupTurnDriver()
        self.deliver = deliver ?? { session, path, text, id, options, store in
            try await driver.send(session: session, directory: path, prompt: text, requestID: id,
                                  options: options, store: store)
        }
    }

    convenience init(file: URL?, deliver: @escaping @MainActor (Session, String, String, UUID, AppStore) async throws -> String) {
        self.init(file: file) { session, path, text, id, options, store in
            guard options == .init() else { throw GroupTurnFailure.settings }
            return try await deliver(session, path, text, id, store)
        }
    }

    func load(retry: Bool = false) async {
        guard !loading, !ready || retry, running.isEmpty, locked.isEmpty else { return }
        loading = true
        ready = false
        defer { loading = false }
        issue = nil
        do {
            if retry && onDisk { await archive.close() }
            rooms = try await RoomArchive.restore(archive)
            lastTopic = Dictionary(uniqueKeysWithValues: rooms.compactMap { room in
                selectedTopic(in: room).map { (room.id, $0) }
            })
            ready = true
            collectDepartures()
            await departureTask?.value
        } catch GroupArchive.Failure.inUse {
            issue = .inUse
        } catch {
            ready = false
            issue = .storage
        }
    }

    // The session scan and group archive load independently. An empty
    // index, disabled client, missing file or unavailable model is not a leave.
    func libraryDidChange(_ store: AppStore) {
        libraryStore = store
        collectDepartures()
    }

    private func collectDepartures() {
        guard ready, issue == nil, let store = libraryStore else { return }
        for room in rooms {
            for member in room.profile.members where store.sessionsByID[member.sessionID]?.archived == true {
                departures[room.id, default: []].insert(member.id)
            }
        }
        guard !departures.isEmpty, departureTask == nil else { return }
        departureTask = Task { [self] in
            defer { departureTask = nil }
            while ready, issue == nil, let id = departures.keys.first {
                await waitForWrite(id)
                guard ready, issue == nil, let ids = departures.removeValue(forKey: id) else { break }
                guard var next = room(id) else { continue }
                // Use the membership UUID. A subsequent explicit rejoin has a
                // new identity even when the source and alias are identical.
                let leaving = next.profile.members.filter { ids.contains($0.id) }
                guard !leaving.isEmpty else { continue }
                let events = leaving.map { GroupMessage(archived: $0) }
                next.profile.members.removeAll { ids.contains($0.id) }
                next.profile.repairMemberMotifs()
                for event in events { next.append(event) }
                // Commit the new roster and its timeline events atomically.
                do { try await persist(next, changes: events) }
                catch {
                    departures[id, default: []].formUnion(ids)
                    break
                }
            }
        }
    }

    func room(_ id: UUID) -> GroupRoom? { rooms.first { $0.id == id } }
    func selectedTopic(in room: GroupRoom) -> UUID? {
        let selected = lastTopic[room.id]
        if room.profile.contains(topic: selected) { return selected }
        return room.profile.hasMainConversation ? nil : room.profile.topics.first?.id
    }
    func owner(of sessionID: String) -> GroupRoom? {
        rooms.first { $0.profile.members.contains { $0.sessionID == sessionID } }
    }
    let inserted = PassthroughSubject<GroupDraftKey, Never>()
    func draft(_ key: GroupDraftKey) -> GroupDraft { drafts[key] ?? GroupDraft() }

    @discardableResult
    func insert(_ text: String, into key: GroupDraftKey, onlyIfEmpty: Bool) -> Bool {
        guard let room = room(key.group), room.profile.contains(topic: key.topic),
              lastTopic[key.group] == key.topic, !text.isEmpty, !text.utf8.contains(0) else { return false }
        var current = draft(key)
        if onlyIfEmpty {
            guard current.isVacant else { return false }
            current = GroupDraft()
        }
        current.replaceText(current.text.isEmpty ? text : current.text + "\n\n" + text, members: room.profile.members)
        edit(current, at: key)
        inserted.send(key)
        return true
    }
    func edit(_ value: GroupDraft, at key: GroupDraftKey) {
        guard room(key.group)?.profile.contains(topic: key.topic) == true else { return }
        drafts[key] = value.isVacant ? nil : value
    }

    // A pending avatar change leaves the reviewed assignments intact.
    func workLocked(_ id: UUID) -> Bool { locked.contains(id) && !motifWrites.contains(id) }

    // Wait only for the current journal transaction, never for a reply. After
    // waking, take a fresh room snapshot so neither writer loses the other's work.
    private func waitForWrite(_ id: UUID) async {
        while locked.contains(id) {
            await withCheckedContinuation { writeWaiters[id, default: []].append($0) }
        }
    }

    private func unlock(_ id: UUID) {
        locked.remove(id)
        motifWrites.remove(id)
        writeWaiters.removeValue(forKey: id)?.forEach { $0.resume() }
    }

    /// Revisions protect against an old editor, a moved member, and simultaneous
    /// windows. Never publish an optimistic change that failed to reach disk.
    private func persist(_ updated: GroupRoom, changes: [GroupMessage], removing: [UUID] = [], motifsOnly: Bool = false,
                         authorized: @MainActor () -> Bool = { true }) async throws {
        let id = updated.id
        guard ready, issue == nil, (room(id)?.revision ?? 0) == updated.revision else { throw GroupIssue.stale }
        guard locked.insert(id).inserted else { throw GroupIssue.busy }
        if motifsOnly { motifWrites.insert(id) }
        defer { unlock(id) }
        do {
            var saved = updated
            let payload = try await RoomArchive.encode(updated.profile, changes: changes)
            guard authorized() else { throw CancellationError() }
            saved.revision = try await archive.commit(id: id, expectedRevision: updated.revision,
                                                      header: payload.header, entries: payload.entries, removing: removing)
            if !motifsOnly { saved.workRevision = saved.revision }
            if let i = rooms.firstIndex(where: { $0.id == id }) { rooms[i] = saved }
            else { rooms.append(saved) }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            issue = .storage
            throw GroupIssue.storage
        }
    }

    func setMotif(_ motif: Int, in group: UUID, member: UUID?, replacing expected: Int,
                  authorized: @MainActor () -> Bool = { true }) async throws {
        guard authorized(), !Task.isCancelled else { throw CancellationError() }
        guard (0..<ScoreTheme.count).contains(motif), (0..<ScoreTheme.count).contains(expected)
        else { throw GroupIssue.invalid }
        await waitForWrite(group)
        guard authorized(), !Task.isCancelled else { throw CancellationError() }
        guard ready, !loading, issue == nil, var next = room(group) else { throw GroupIssue.stale }
        let current: Int
        if let member {
            guard let index = next.profile.members.firstIndex(where: { $0.id == member }) else { throw GroupIssue.stale }
            current = next.profile.members[index].motif
            next.profile.members[index].motif = motif
        } else {
            current = next.profile.motif
            next.profile.motif = motif
        }
        if current == motif { return }
        guard current == expected else { throw GroupIssue.stale }
        if let member, next.profile.occupiedMotifs(excluding: member).contains(motif) { throw GroupIssue.invalid }
        try await persist(next, changes: [], motifsOnly: true) { authorized() && !Task.isCancelled }
    }

    func setConversationMotif(_ motif: Int, at key: GroupDraftKey, replacing expected: Int) async throws {
        guard (0..<ScoreTheme.count).contains(motif), (0..<ScoreTheme.count).contains(expected)
        else { throw GroupIssue.invalid }
        await waitForWrite(key.group)
        try Task.checkCancellation()
        guard ready, !loading, issue == nil, var next = room(key.group),
              let current = next.profile.conversationMotif(key.topic) else { throw GroupIssue.stale }
        if current == motif { return }
        guard current == expected else { throw GroupIssue.stale }
        if let topic = key.topic {
            guard let index = next.profile.topics.firstIndex(where: { $0.id == topic }) else { throw GroupIssue.stale }
            next.profile.topics[index].motif = motif
        } else {
            next.profile.mainConversationMotif = motif
        }
        try await persist(next, changes: [], motifsOnly: true) { !Task.isCancelled }
    }

    func save(_ profile: GroupProfile, revision: Int) async throws {
        guard ready, !loading else { throw GroupIssue.stale }
        let current = room(profile.id)
        let motifsOnly = current?.profile.sameWork(as: profile) == true
        guard !editingRoster, motifsOnly || !running.contains(profile.id) else { throw GroupIssue.busy }
        editingRoster = true
        defer { editingRoster = false }
        var next = current ?? GroupRoom(profile)
        guard next.revision == revision else { throw GroupIssue.stale }
        // Generic edits must not orphan messages by removing conversations.
        guard profile.mainHidden == current?.profile.mainHidden,
              Set(next.profile.topics.map(\.id)).isSubset(of: Set(profile.topics.map(\.id))) else {
            throw GroupIssue.invalid
        }
        if next.profile.directory != nil && next.profile.directory != profile.directory { throw GroupIssue.stale }
        for (agent, binding) in next.profile.projectKeys where profile.projectKeys[agent] != binding { throw GroupIssue.stale }
        let joining = profile.members.filter { current?.profile.member($0.id) == nil }
        for member in profile.members {
            if let previous = current?.profile.member(member.id) {
                guard previous.sessionID == member.sessionID, previous.directory == member.directory,
                      previous.projectID == member.projectID, previous.codexProjectID == member.codexProjectID,
                      previous.standalone == member.standalone, previous.joinedAfter == member.joinedAfter
                else { throw GroupIssue.stale }
            } else if member.joinedAfter != next.messages.count { throw GroupIssue.stale }
        }
        next.profile = profile
        next.profile.repairConversationMotifs()
        if let previous = current?.profile, previous.members.count > ScoreTheme.count,
           profile.members.count < previous.members.count {
            next.profile.repairMemberMotifs()
        }
        guard next.valid(in: rooms) else { throw GroupIssue.invalid }
        func eligible() -> Bool {
            guard let store = libraryStore else { return true }
            return joining.allSatisfy { member in
                guard let session = store.groupCandidate(member.sessionID) else { return false }
                return member.matches(session)
            }
        }
        guard eligible() else { throw GroupIssue.missing }
        do { try await persist(next, changes: [], motifsOnly: motifsOnly, authorized: eligible) }
        catch is CancellationError { throw GroupIssue.missing }
        // A scan could have completed during the SQLite transaction.
        if !joining.isEmpty { collectDepartures() }
    }

    func deleteConversation(in id: UUID, topic: UUID?, revision: Int) async throws {
        guard ready, !loading, issue == nil, let current = room(id),
              current.revision == revision, current.profile.contains(topic: topic) else { throw GroupIssue.stale }
        guard !editingRoster, !running.contains(id), !locked.contains(id) else { throw GroupIssue.busy }
        editingRoster = true
        defer { editingRoster = false }
        let (next, removed) = current.deletingConversation(topic)
        guard next.valid(in: rooms) else { throw GroupIssue.invalid }
        try await persist(next, changes: [], removing: removed)
        let key = GroupDraftKey(group: id, topic: topic)
        drafts[key] = nil
        lastTopic[id] = selectedTopic(in: next)
        if topic == nil && lastTopic[id] == nil { inserted.send(key) }
    }

    func delete(_ id: UUID, revision: Int) async throws {
        guard ready, issue == nil, room(id)?.revision == revision else { throw GroupIssue.stale }
        guard !editingRoster, !running.contains(id), locked.insert(id).inserted else { throw GroupIssue.busy }
        editingRoster = true
        defer { unlock(id); editingRoster = false }
        do {
            try await archive.remove(id: id, expectedRevision: revision)
            rooms.removeAll { $0.id == id }
            drafts = drafts.filter { $0.key.group != id }
            lastTopic[id] = nil
        } catch {
            issue = .storage
            throw GroupIssue.storage
        }
    }

    func stopAfterCurrent(_ id: UUID) {
        if running.contains(id) { stopping.insert(id) }
    }

    func session(_ member: GroupMember, store: AppStore) -> Session? {
        guard let current = store.groupCandidate(member.sessionID), member.matches(current) else { return nil }
        return current
    }

    // The composer can use in-memory checks without reading client catalogs.
    // Once reviewed, always validate the exact source and settings on the plan.
    func available(in room: GroupRoom, store: AppStore, model: String? = nil) -> Set<UUID> {
        Set(room.profile.members.compactMap { member in
            guard !conflicts(with: [member.directory]),
                  (try? destination(member, store: store, options: .init(model: model))) != nil else { return nil }
            return member.id
        })
    }

    private func destination(_ target: GroupPlan.Target, store: AppStore) throws -> Session {
        try destination(target.member, store: store, options: target.options, title: target.modelTitle, source: target.source)
    }

    private func destination(_ member: GroupMember, store: AppStore, options: ReplyOptions,
                             title: String? = nil, source: URL? = nil) throws -> Session {
        guard let session = session(member, store: store), !store.isQuitting else { throw GroupIssue.missing }
        if let source, session.sourceFile != source { throw GroupIssue.missing }
        guard member.participation != .paused, store.conversationOutbox.canReserveGroupTurn(member.sessionID),
              store.movingCodexID != member.sessionID,
              !store.agentLoops.contains(where: { $0.phase.isActive && $0.targetURI == session.link.absoluteString })
        else { throw GroupIssue.unavailable }
        if session.isAntigravityDesktop {
            if let issue = ReplyCatalog.DesktopIssue.status(for: session, connection: store.desktopConnections[member.directory]) {
                throw issue
            }
            if store.pendingConnections[member.directory] != nil { throw GroupIssue.unavailable }
        }
        if GroupQuota.knownBlocked(session, store: store, options: options, modelTitle: title) {
            throw GroupIssue.quota
        }
        return session
    }

    private func checkQuota(_ target: GroupPlan.Target, store: AppStore) async throws {
        let session = try destination(target, store: store)
        if await GroupQuota.blocked(session, store: store, options: target.options, modelTitle: target.modelTitle) {
            throw GroupIssue.quota
        }
    }

    private func conflicts(with roots: Set<String>) -> Bool {
        activeDirectories.contains { active in
            roots.contains { root in
                active == root || active.hasPrefix(root + "/") || root.hasPrefix(active + "/")
            }
        }
    }

    /// The review sheet and submission use the same checks. Check again
    /// after any suspension instead of relying on a previous UI snapshot.
    func validate(_ plan: GroupPlan, store: AppStore) throws {
        let id = plan.groupID
        guard ready, !loading, issue == nil, let room = room(id), room.workRevision == plan.revision,
              room.message(plan.id) == nil, store.sourceGeneration == plan.generation else { throw GroupIssue.stale }
        guard !workLocked(id), !running.contains(id),
              !conflicts(with: Set(plan.targets.map { $0.member.directory })) else { throw GroupIssue.busy }
        for target in plan.targets {
            guard room.profile.member(target.member.id)?.sameAssignment(as: target.member) == true else { throw GroupIssue.stale }
            _ = try destination(target, store: store)
        }
    }

    func validationIssue(_ plan: GroupPlan, store: AppStore) -> String? {
        do { try validate(plan, store: store); return nil }
        catch { return error.localizedDescription }
    }

    /// Commit the user message and ALL request IDs before the first native
    /// turn. A new view, crash or missing receipt can never restart the queue.
    func submit(_ plan: GroupPlan, store: AppStore,
                authorized: @escaping @MainActor () -> Bool = { true }) async throws {
        let id = plan.groupID
        await waitForWrite(id)
        guard authorized() else { throw CancellationError() }
        try validate(plan, store: store)
        for target in plan.targets {
            guard authorized() else { throw CancellationError() }
            try await checkQuota(target, store: store)
            guard authorized() else { throw CancellationError() }
        }
        await waitForWrite(id)
        try validate(plan, store: store)
        guard authorized() else { throw CancellationError() }
        guard var room = room(id) else { throw GroupIssue.stale }
        let roots = Set(plan.targets.map { $0.member.directory })
        room.append(plan.message)
        let generation = store.sourceGeneration
        if !plan.targets.isEmpty {
            activePlans[id] = plan.id
            running.insert(id)
            activeDirectories.formUnion(roots)
        }
        do { try await persist(room, changes: [plan.message]) }
        catch {
            activePlans[id] = nil
            running.remove(id)
            activeDirectories.subtract(roots)
            throw error
        }
        guard !plan.targets.isEmpty else { return }
        // The shelf is owned by AppStore and outlives navigation and window closure.
        Task { [self, store] in
            defer {
                activePlans[id] = nil
                running.remove(id)
                stopping.remove(id)
                activeDirectories.subtract(roots)
            }
            await run(plan, store: store, generation: generation, authorized: authorized)
        }
    }

    private func run(_ plan: GroupPlan, store: AppStore, generation: Int,
                     authorized: @escaping @MainActor () -> Bool) async {
        // A presence question needs no other member’s answer. Keep the group
        // reservation until all started turns finish, including on stop.
        if plan.discussion == .round && plan.message.isGroupCheckIn {
            await withTaskGroup(of: Void.self) { group in
                for index in plan.targets.indices {
                    // Bound the number of native clients even in legacy large groups.
                    if index >= 4 { await group.next() }
                    group.addTask {
                        _ = await self.runTarget(index, in: plan, store: store, generation: generation,
                                                 authorized: authorized, previous: nil, replies: [])
                    }
                }
            }
            return
        }

        var previous: String?
        var replies: [GroupMessage] = []
        for index in plan.targets.indices {
            guard issue == nil else { return }
            let answer = await runTarget(index, in: plan, store: store, generation: generation,
                                         authorized: authorized, previous: previous, replies: replies)
            if let answer, plan.discussion != nil { replies.append(answer) }
            previous = answer?.text
        }
    }

    private func runTarget(_ index: Int, in plan: GroupPlan, store: AppStore, generation: Int,
                           authorized: @MainActor () -> Bool, previous: String?,
                           replies: [GroupMessage]) async -> GroupMessage? {
        let target = plan.targets[index]
        let id = plan.groupID
        func permitted() -> Bool {
            authorized() && generation == store.sourceGeneration && !store.isQuitting && !Task.isCancelled && !stopping.contains(id)
        }
        await waitForWrite(id)
        guard var current = room(id), issue == nil else { return nil }
        let member = target.member
        var result: GroupReceipt.Phase = .skipped
        var answer: GroupMessage?
        var quiet = false
        if permitted(), current.profile.member(member.id)?.sameAssignment(as: member) == true {
            let delivery: (String, [UUID])
            do {
                delivery = try GroupConversation.delivery(target.prompt, replies: replies, language: plan.language)
            } catch {
                guard let failed = current.setPhase(.handoff, request: target.id, messageID: plan.id) else { return nil }
                do { try await persist(current, changes: [failed]) } catch { return nil }
                stopping.insert(id)
                return nil
            }
            guard let pending = current.setPhase(.sending, request: target.id, messageID: plan.id,
                                                 including: delivery.1) else { return nil }
            do { try await persist(current, changes: [pending]) } catch { return nil }
            if permitted() {
                do {
                    try await checkQuota(target, store: store)
                    await waitForWrite(id)
                    guard permitted(), issue == nil, departures[id]?.contains(member.id) != true,
                          room(id)?.profile.member(member.id)?.sameAssignment(as: member) == true
                    else { throw CancellationError() }
                    let initial = try destination(target, store: store)
                    let prompt: String
                    if let sequence = plan.sequence, index > 0 {
                        guard let previous else { throw CancellationError() }
                        do { prompt = try sequence.prompt(plan.goal, at: index, previous: previous, language: plan.language) }
                        catch { throw GroupIssue.workSize }
                    } else { prompt = delivery.0 }
                    let text = try await deliver(initial, member.directory, prompt, target.id, target.options, store)
                    if generation == store.sourceGeneration, session(member, store: store)?.sourceFile == target.source,
                       room(id)?.profile.member(member.id)?.sameAssignment(as: member) == true, !text.isEmpty {
                        result = .replied
                        if let mode = plan.discussion {
                            let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            quiet = GroupConversation.isQuiet(body) || (mode != .round && replies.contains {
                                $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == body
                            })
                        }
                        if !quiet { answer = plan.response(text, from: member) }
                    } else { result = .uncertain }
                } catch let failure as GroupTurnFailure {
                    switch failure {
                    case .busy: result = .busy
                    case .settings: result = .settings
                    case .unanswered: result = .ended
                    case .failed: result = .failed
                    case .oversized: result = .oversized
                    default: result = failure.mayHaveSent ? .uncertain : .unavailable
                    }
                } catch is CancellationError { result = .skipped }
                catch GroupIssue.workSize { result = .handoff }
                catch GroupIssue.quota { result = .exhausted }
                catch is ReplyCatalog.DesktopIssue { result = .unavailable }
                catch is GroupIssue { result = .unavailable }
                catch { result = .uncertain }
            }
        }
        await waitForWrite(id)
        guard var latest = room(id), issue == nil else { return nil }
        if answer != nil && (latest.profile.member(member.id) == nil ||
                             session(member, store: store)?.sourceFile != target.source) {
            answer = nil
            result = .uncertain
        }
        guard let entry = latest.setPhase(result, request: target.id, messageID: plan.id, quiet: quiet) else { return nil }
        var changes = [entry]
        if let answer { latest.append(answer); changes.append(answer) }
        do { try await persist(latest, changes: changes) } catch { return nil }
        // A failed turn can have side effects even without a usable reply.
        // Only independent, read-only check-ins may still start another member.
        let incompleteDiscussion = plan.discussion != nil && [.ended, .failed, .oversized].contains(result)
        if !(plan.discussion == .round && plan.message.isGroupCheckIn),
           result == .uncertain || incompleteDiscussion || (plan.sequence != nil && result != .replied) {
            stopping.insert(id)
        }
        return answer
    }
}

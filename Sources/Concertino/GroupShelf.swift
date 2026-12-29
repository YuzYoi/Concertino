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
                      profile.contains(topic: message.topic) else { throw GroupIssue.storage }
                if message.receipts.contains(where: { $0.phase.inProgress }) {
                    for i in message.receipts.indices where message.receipts[i].phase.inProgress {
                        message.receipts[i].phase = message.receipts[i].phase == .queued ? .skipped : .uncertain
                    }
                    changes.append(.init(id: item.id, data: try JSONEncoder().encode(message)))
                }
                room.append(message)
            }
            guard room.valid(in: rooms) else { throw GroupIssue.storage }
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
    private var writeWaiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private var motifWrites = Set<UUID>()
    private var activeDirectories = Set<String>()
    private var drafts: [GroupDraftKey: GroupDraft] = [:]
    @Published var lastTopic: [UUID: UUID] = [:]
    @Published var activityJump: ConversationActivity.GroupJump?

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
            ready = true
        } catch GroupArchive.Failure.inUse {
            issue = .inUse
        } catch {
            ready = false
            issue = .storage
        }
    }

    func room(_ id: UUID) -> GroupRoom? { rooms.first { $0.id == id } }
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
    func edit(_ value: GroupDraft, at key: GroupDraftKey) { drafts[key] = value.isVacant ? nil : value }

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
    private func persist(_ updated: GroupRoom, changes: [GroupMessage], motifsOnly: Bool = false,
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
                                                      header: payload.header, entries: payload.entries)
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
        try await persist(next, changes: [], motifsOnly: true) { authorized() && !Task.isCancelled }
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
        if next.profile.directory != nil && next.profile.directory != profile.directory { throw GroupIssue.stale }
        for (agent, binding) in next.profile.projectKeys where profile.projectKeys[agent] != binding { throw GroupIssue.stale }
        for member in profile.members where next.profile.member(member.id) == nil || next.revision == 0 {
            guard member.joinedAfter == next.messages.count else { throw GroupIssue.stale }
        }
        next.profile = profile
        guard next.valid(in: rooms) else { throw GroupIssue.invalid }
        try await persist(next, changes: [], motifsOnly: motifsOnly)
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
        guard store.workspace.enabledAgents.contains(member.agent),
              let current = store.sessionsByID[member.sessionID], member.matches(current) else { return nil }
        return current
    }

    private func destination(_ target: GroupPlan.Target, store: AppStore) throws -> Session {
        let member = target.member
        guard let session = session(member, store: store), !store.ensemble.quitting,
              session.sourceFile == target.source else { throw GroupIssue.missing }
        guard member.participation != .paused, !store.conversationOutbox.busy(member.sessionID),
              !store.ensemble.owns(member.sessionID), store.movingCodexID != member.sessionID,
              !store.agentLoops.contains(where: { $0.phase.isActive && $0.targetURI == session.link.absoluteString })
        else { throw GroupIssue.unavailable }
        if session.isAntigravityDesktop {
            if let issue = ReplyCatalog.DesktopIssue.status(for: session, connection: store.desktopConnections[member.directory]) {
                throw issue
            }
            if store.pendingConnections[member.directory] != nil { throw GroupIssue.unavailable }
        }
        if GroupQuota.knownBlocked(session, store: store, options: target.options, modelTitle: target.modelTitle) {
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

    private func run(_ plan: GroupPlan, store: AppStore, generation: Int, authorized: @MainActor () -> Bool) async {
        let id = plan.groupID
        func permitted() -> Bool {
            authorized() && generation == store.sourceGeneration && !store.ensemble.quitting && !Task.isCancelled && !stopping.contains(id)
        }
        var previous: String?
        for (index, target) in plan.targets.enumerated() {
            await waitForWrite(id)
            guard var current = room(id), issue == nil else { return }
            let member = target.member
            var result: GroupReceipt.Phase = .skipped
            var answer: GroupMessage?
            if permitted(), current.profile.member(member.id)?.sameAssignment(as: member) == true {
                guard let pending = current.setPhase(.sending, request: target.id, messageID: plan.id) else { return }
                do { try await persist(current, changes: [pending]) } catch { return }
                if permitted() {
                    do {
                        try await checkQuota(target, store: store)
                        guard permitted() else { throw CancellationError() }
                        let initial = try destination(target, store: store)
                        let prompt: String
                        if let sequence = plan.sequence, index > 0 {
                            guard let previous else { throw CancellationError() }
                            do { prompt = try sequence.prompt(plan.goal, at: index, previous: previous, language: plan.language) }
                            catch { throw GroupIssue.workSize }
                        } else { prompt = target.prompt }
                        let text = try await deliver(initial, member.directory, prompt, target.id, target.options, store)
                        if generation == store.sourceGeneration, session(member, store: store)?.sourceFile == target.source,
                           room(id)?.profile.member(member.id)?.sameAssignment(as: member) == true, !text.isEmpty {
                            result = .replied
                            answer = plan.response(text, from: member)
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
            guard var latest = room(id),
                  let entry = latest.setPhase(result, request: target.id, messageID: plan.id) else { return }
            var changes = [entry]
            if let answer { latest.append(answer); changes.append(answer) }
            do { try await persist(latest, changes: changes) } catch { return }
            // Unknown delivery could still be actively writing the same project.
            if result == .uncertain || (plan.sequence != nil && result != .replied) { stopping.insert(id) }
            previous = answer?.text
        }
    }
}

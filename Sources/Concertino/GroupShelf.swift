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
            room.profile.repairHostMotif()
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
    typealias PrepareHostInput = @Sendable () async throws -> String
    typealias HostReply = @Sendable (GroupHost, @escaping PrepareHostInput, CodexGroupFollowUp?, @escaping GroupHostLookup) async throws -> String
    @MainActor private final class HostBatch {
        var posts: [GroupMessage]
        var turn: GroupHostTurn?
        var beforeAmendment: GroupHostTurn?
        var inputReleased = false
        var requested: [GroupArrangement.HostCall] = []
        var finishedChecks = false
        var suppliedSnapshot = false
        var hasPrivateResult = false
        var recall: GroupMessage.HostRecall {
            if suppliedSnapshot { return .excluded }
            if requested.isEmpty { return .exchange }
            // Never replay observations. Only keep independent user decisions
            // alongside a public lookup, never a private request or operation.
            guard posts.count > 1, requested.allSatisfy({
                !GroupHostTools.isSensitive($0) && !GroupHostTools.isOperation($0)
            }) else { return .excluded }
            return .decisions
        }
        init(_ first: GroupMessage) { posts = [first] }
    }
    private var pendingHosts: [UUID: @MainActor () -> Bool] = [:]
    private let archive: GroupArchive
    private let onDisk: Bool
    private let deliver: Deliver
    private let hostReply: HostReply
    private let prepareClient: GroupHostPreparation.Launch?
    private var typing: GroupHostPreparation?
    private var retiringClient: Task<Void, Never>?
    private var claimedClients = [UUID: GroupHostPreparation]()
    private var hostTurns = [UUID: Task<String, Error>]()
    @Published private(set) var rooms: [GroupRoom] = []
    @Published private(set) var ready = false
    @Published private(set) var issue: GroupIssue?
    @Published private(set) var locked = Set<UUID>()
    @Published private(set) var activePlans: [UUID: Set<UUID>] = [:]
    // A submit owns only the outgoing draft until it is durable. Keep
    // destructive edits out of that gap without blocking the next keystroke.
    @Published private var postingDrafts = [GroupDraftKey: [UUID]]()
    private var draftWaiters = [UUID: CheckedContinuation<Bool, Never>]()
    var running: Set<UUID> { Set(activePlans.keys).union(postingDrafts.keys.map(\.group)) }
    private var queues = [UUID: GroupTurnQueue]()
    @Published private(set) var stopping = Set<UUID>()
    private var loading = false
    private var editingRoster = false
    private weak var libraryStore: AppStore?
    private var departures: [UUID: Set<UUID>] = [:]
    private var departureTask: Task<Void, Never>?
    private var writeWaiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private var motifWrites = Set<UUID>()
    private var activeDirectories = [UUID: Set<String>]()
    // A second message may have exactly the same text as its predecessor.
    // Use edit identity, never string equality alone, to clear a draft.
    private var drafts: [GroupDraftKey: (id: UUID, value: GroupDraft, attempted: Bool)] = [:]
    private var unsaved: [GroupDraftKey: [GroupDraft]] = [:]
    @Published var lastTopic: [UUID: UUID] = [:] {
        didSet {
            if let key = typing?.key, lastTopic[key.group] != key.topic { stopPreparing(at: key) }
        }
    }

    convenience init(file: URL?, deliver: Deliver? = nil) {
        self.init(file: file, hostClient: { try await $0.reply(to: $1, followUp: $2, lookup: $3) },
                  prepareClient: GroupHostPreparation.connect, deliver: deliver)
    }

    convenience init(file: URL?, hostReply: @escaping @Sendable (GroupHost, String) async throws -> String,
                     deliver: Deliver? = nil) {
        self.init(file: file, hostClient: { host, prepare, _, _ in try await hostReply(host, prepare()) }, deliver: deliver)
    }

    init(file: URL?, hostClient: @escaping HostReply, prepareClient: GroupHostPreparation.Launch? = nil,
         deliver: Deliver? = nil) {
        onDisk = file != nil
        self.hostReply = hostClient
        self.prepareClient = prepareClient
        archive = GroupArchive(file: file, exclusive: true)
        let driver = GroupTurnDriver(transport: .init(changes: { await $0.originalReceiptChanges() }))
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
        stopPreparing()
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
            libraryStore?.reconcileGroupRoutes()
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
                next.profile.repairHostMotif()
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
    let draftCleared = PassthroughSubject<GroupDraftKey, Never>()
    let draftChanged = PassthroughSubject<GroupDraftKey, Never>()
    let recoveryRequested = PassthroughSubject<GroupDraftKey, Never>()
    func draft(_ key: GroupDraftKey) -> GroupDraft { drafts[key]?.value ?? GroupDraft() }
    func draftID(_ key: GroupDraftKey) -> UUID? { drafts[key]?.id }

    func edit(_ value: GroupDraft, at key: GroupDraftKey) {
        guard room(key.group)?.profile.contains(topic: key.topic) == true, value != draft(key) else { return }
        // Repeated edits, leaving and returning, and adding/removing an @
        // must not keep starting new clients for the same composition.
        let attempted = drafts[key]?.attempted == true && !value.trimmed.isEmpty
        drafts[key] = value.isVacant ? nil : (UUID(), value, attempted)
        if typing?.key == key && (!attempted || !canPrepare(value)) { stopPreparing(at: key) }
    }

    private func canPrepare(_ value: GroupDraft) -> Bool {
        guard value.text.utf8.count <= 64_000, !value.text.contains("@"), !value.text.contains("＠"),
              !value.trimmed.isEmpty else { return false }
        // The composer's asynchronous preview resolves large pastes.
        if value.text.utf8.count >= GroupLongRequest.threshold { return true }
        return (value.quoting != nil || !GroupQuickReply.supports(value.text)) &&
            GroupRouter.hostRoute(value.text, candidates: []) == .ask
    }

    func canPrepareHost(at key: GroupDraftKey, claiming draftID: UUID? = nil) -> Bool {
        guard !postingDrafts.contains(where: { $0.key.group == key.group && $0.value.first != draftID }),
              let host = room(key.group)?.profile.host(in: key.topic), host.agent == .antigravity else { return false }
        return queues[key.group]?.canPrepareDraft(host: host.id, topic: key.topic) != false
    }

    // Only a committed edit in the active text view calls this. Reopening
    // a draft, composing marked text or focusing the window does not.
    func prepareHostWhileTyping(at key: GroupDraftKey, store: AppStore, language: String,
                                resolved: (GroupLongRequest, GroupChoice)? = nil) {
        let value = draft(key)
        if let (request, choice) = resolved {
            guard request.draft == value, request.group == key.group, request.topic == key.topic,
                  request.revision == room(key.group)?.workRevision else { return }
            guard choice.kind == .host else { stopPreparing(at: key); return }
        } else if value.text.utf8.count >= GroupLongRequest.threshold { return }
        guard let prepareClient, ready, !loading, !editingRoster, issue == nil,
              !store.isQuitting, store.workspace.enabledAgents.contains(.antigravity),
              canPrepareHost(at: key), lastTopic[key.group] == key.topic,
              let room = room(key.group), room.profile.contains(topic: key.topic),
              let host = room.profile.host(in: key.topic), host.agent == .antigravity, host.valid,
              GroupQuota.decision(for: host.agent, store: store, model: host.model) != true else {
            stopPreparing(at: key)
            return
        }
        if let typing, typing.key == key, typing.host == host, typing.generation == store.sourceGeneration { return }
        stopPreparing()
        guard drafts[key]?.attempted == false, canPrepare(value),
              resolved != nil || GroupChoice.choose(value, in: room, available: [], topic: key.topic, discussion: true, language: language).kind == .host
        else { return }
        drafts[key]?.attempted = true
        typing = GroupHostPreparation(key: key, host: host, generation: store.sourceGeneration,
                                      after: retiringClient, launch: prepareClient)
    }

    func stopPreparing(at key: GroupDraftKey? = nil) {
        guard let typing, key == nil || key == typing.key else { return }
        retire(typing)
        self.typing = nil
    }

    private func retire(_ preparation: GroupHostPreparation?) {
        guard let exiting = preparation?.discard() else { return }
        let previous = retiringClient
        retiringClient = Task {
            await previous?.value
            _ = await exiting.result
        }
    }

    func takeDraft(_ key: GroupDraftKey, id: UUID, enqueue: Bool = false) -> GroupDraft? {
        guard enqueue || postingDrafts[key] == nil, drafts[key]?.id == id,
              ready, !loading, issue == nil, !(editingRoster && workLocked(key.group)),
              room(key.group)?.profile.contains(topic: key.topic) == true else { return nil }
        postingDrafts[key, default: []].append(id)
        if typing?.key == key {
            claimedClients[id] = typing
            typing = nil
        }
        let value = drafts.removeValue(forKey: key)?.value
        draftChanged.send(key)
        return value
    }

    func isPosting(_ key: GroupDraftKey) -> Bool { postingDrafts[key] != nil }

    // Capture each return key immediately. Only the preparation and commit
    // are ordered here. Once persisted, replies use their own queue.
    func waitForDraftTurn(_ key: GroupDraftKey, id: UUID) async -> Bool {
        guard let pending = postingDrafts[key], pending.contains(id), draftWaiters[id] == nil else { return false }
        if pending.first == id { return true }
        return await withCheckedContinuation { draftWaiters[id] = $0 }
    }

    func finishDraft(_ key: GroupDraftKey, id: UUID, failed: GroupDraft? = nil, composing: Bool = false) {
        guard postingDrafts[key]?.first == id else { return }
        retire(claimedClients.removeValue(forKey: id))
        postingDrafts[key]?.removeFirst()
        if let failed { unsaved[key, default: []].append(failed) }
        if let next = postingDrafts[key]?.first {
            draftWaiters.removeValue(forKey: next)?.resume(returning: true)
            return
        }
        postingDrafts[key] = nil
        recoverDraft(key, composing: composing)
        if composing && unsaved[key] != nil { recoveryRequested.send(key) }
    }

    // On a failed save, never replace or join the next message the user
    // already started. Bring back the original when the composer is free.
    func recoverDraft(_ key: GroupDraftKey, composing: Bool = false) {
        guard !composing, postingDrafts[key] == nil, drafts[key] == nil,
              var queue = unsaved[key], !queue.isEmpty,
              room(key.group)?.profile.contains(topic: key.topic) == true else { return }
        edit(queue.removeFirst(), at: key)
        unsaved[key] = queue.isEmpty ? nil : queue
        draftChanged.send(key)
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
            guard current == expected || current == motif else { throw GroupIssue.stale }
            if current != motif, next.profile.unavailableMemberMotifs(excluding: member).contains(motif) { throw GroupIssue.invalid }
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
        guard profile.acceptsMotifChanges(from: current?.profile) else { throw GroupIssue.invalid }
        next.profile = profile
        if let previous = current?.profile, previous.members.count > ScoreTheme.count,
           profile.members.count < previous.members.count {
            next.profile.repairMemberMotifs()
        }
        next.profile.repairHostMotif()
        guard next.valid(in: rooms) else { throw GroupIssue.invalid }
        func eligible() -> Bool {
            guard let store = libraryStore else { return true }
            return joining.allSatisfy { member in
                guard let session = store.groupCandidate(member.sessionID) else { return false }
                return member.matches(session)
            }
        }
        guard eligible() else { throw GroupIssue.missing }
        if let key = typing?.key, key.group == profile.id, profile.host(in: key.topic) != typing?.host {
            stopPreparing(at: key)
        }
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
        stopPreparing(at: key)
        drafts[key] = nil
        unsaved[key] = nil
        lastTopic[id] = selectedTopic(in: next)
        if topic == nil && lastTopic[id] == nil { draftCleared.send(key) }
    }

    func delete(_ id: UUID, revision: Int) async throws {
        guard ready, issue == nil, let index = rooms.firstIndex(where: { $0.id == id }),
              rooms[index].revision == revision else { throw GroupIssue.stale }
        guard !editingRoster, !running.contains(id), locked.insert(id).inserted else { throw GroupIssue.busy }
        editingRoster = true
        defer { unlock(id); editingRoster = false }
        do {
            try await archive.remove(id: id, expectedRevision: revision)
            if typing?.key.group == id { stopPreparing() }
            rooms.removeAll { $0.id == id }
            drafts = drafts.filter { $0.key.group != id }
            unsaved = unsaved.filter { $0.key.group != id }
            lastTopic[id] = nil
            libraryStore?.reconcileGroupRoutes(afterRemovalAt: index)
        } catch {
            issue = .storage
            throw GroupIssue.storage
        }
    }

    func isActive(in room: GroupRoom, topic: UUID?) -> Bool {
        activePlans[room.id]?.contains { room.message($0).map { $0.topic == topic } == true } == true
    }

    func sharesHostReply(_ post: UUID) -> Bool {
        guard let task = hostTurns[post] else { return false }
        return hostTurns.contains { $0.key != post && $0.value == task }
    }

    func cancelHostRequests() {
        stopPreparing()
        for client in claimedClients.values { retire(client) }
        claimedClients.removeAll()
        for (group, posts) in activePlans {
            for post in posts where pendingHosts[post] != nil {
                stopAfterCurrent(group, plan: post)
            }
        }
    }

    func stopAfterCurrent(_ id: UUID, plan: UUID? = nil) {
        for post in activePlans[id] ?? [] where plan == nil || plan == post {
            if let task = hostTurns[post] {
                stopping.formUnion(hostTurns.compactMap { $0.value == task ? $0.key : nil })
                task.cancel()
            } else {
                stopping.insert(post)
                queues[id]?.stop(post)
            }
        }
    }

    private func finish(_ id: UUID, plan: UUID) {
        queues[id]?.retire(plan)
        pendingHosts[plan] = nil
        activeDirectories[plan] = nil
        stopping.remove(plan)
        if activePlans[id]?.count == 1 {
            activePlans[id] = nil
            queues[id]?.releaseAfterExit { [weak self] in
                guard let self, self.activePlans[id] == nil else { return }
                self.queues[id] = nil
            }
        } else {
            activePlans[id]?.remove(plan)
        }
    }

    func session(_ member: GroupMember, store: AppStore) -> Session? {
        guard let current = store.groupCandidate(member.sessionID), member.matches(current) else { return nil }
        return current
    }

    // The composer can use in-memory checks without reading client catalogs.
    // Once reviewed, always validate the exact source and settings on the plan.
    func available(in room: GroupRoom, store: AppStore, model: String? = nil) -> Set<UUID> {
        Set(room.profile.members.compactMap { member in
            guard !conflicts(with: [member.directory], except: room.id),
                  (try? destination(member, store: store, options: .init(model: model), posting: room.id)) != nil
            else { return nil }
            return member.id
        })
    }

    private func destination(_ target: GroupPlan.Target, store: AppStore, posting: UUID? = nil) throws -> Session {
        try destination(target.member, store: store, options: target.options, title: target.modelTitle,
                        source: target.source, posting: posting)
    }

    private func destination(_ member: GroupMember, store: AppStore, options: ReplyOptions,
                             title: String? = nil, source: URL? = nil, posting: UUID? = nil) throws -> Session {
        guard let session = session(member, store: store), !store.isQuitting else { throw GroupIssue.missing }
        if let source, session.sourceFile != source { throw GroupIssue.missing }
        let outbox = store.conversationOutbox
        let behindOwnTurn = posting.flatMap { queues[$0] }?.owns(member.sessionID, in: outbox) == true
        guard member.participation != .paused, behindOwnTurn || outbox.canReserveGroupTurn(member.sessionID),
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

    private func checkQuota(_ target: GroupPlan.Target, store: AppStore, posting: UUID? = nil) async throws {
        let session = try destination(target, store: store, posting: posting)
        if await GroupQuota.blocked(session, store: store, options: target.options, modelTitle: target.modelTitle) {
            throw GroupIssue.quota
        }
    }

    private func conflicts(with roots: Set<String>, except group: UUID? = nil) -> Bool {
        guard !roots.isEmpty else { return false }
        let own = group.flatMap { activePlans[$0] } ?? []
        return activeDirectories.contains { plan, directories in
            !own.contains(plan) && directories.contains { active in
                roots.contains { root in
                    active == root || active.hasPrefix(root + "/") || root.hasPrefix(active + "/")
                }
            }
        }
    }

    /// The review sheet and submission use the same checks. Check again
    /// after any suspension instead of relying on a previous UI snapshot.
    func validate(_ plan: GroupPlan, store: AppStore, immediate: Bool = false) throws {
        let id = plan.groupID
        let posting = !immediate && plan.sequence == nil
        guard ready, !loading, issue == nil, let room = room(id), plan.stillApplies(to: room, posting: posting),
              room.message(plan.id) == nil, store.sourceGeneration == plan.generation else { throw GroupIssue.stale }
        guard posting || (!workLocked(id) && !running.contains(id)),
              !conflicts(with: Set(plan.targets.map { $0.member.directory }), except: posting ? id : nil)
        else { throw GroupIssue.busy }
        if let host = plan.host {
            guard !immediate, !store.isQuitting, room.profile.host(in: plan.message.topic) == host,
                  store.workspace.enabledAgents.contains(host.agent) else { throw GroupIssue.unavailable }
            if !plan.localActivity, GroupQuota.decision(for: host.agent, store: store, model: host.model) == true {
                throw GroupIssue.quota
            }
        }
        for target in plan.targets {
            guard room.profile.member(target.member.id)?.sameAssignment(as: target.member) == true else { throw GroupIssue.stale }
            _ = try destination(target, store: store, posting: posting ? id : nil)
        }
    }

    func validationIssue(_ plan: GroupPlan, store: AppStore) -> String? {
        do { try validate(plan, store: store); return nil }
        catch { return error.localizedDescription }
    }

    /// Commit the user message and ALL request IDs before the first native
    /// turn. A new view, crash or missing receipt can never restart the queue.
    func submit(_ plan: GroupPlan, store: AppStore, immediate: Bool = false, draftID: UUID? = nil,
                authorized: @escaping @MainActor () -> Bool = { true }) async throws {
        let id = plan.groupID
        let posting = !immediate && plan.sequence == nil
        await waitForWrite(id)
        guard authorized(), !Task.isCancelled else { throw CancellationError() }
        try validate(plan, store: store, immediate: immediate)
        for target in plan.targets {
            guard authorized(), !Task.isCancelled else { throw CancellationError() }
            try await checkQuota(target, store: store, posting: posting ? id : nil)
        }
        await waitForWrite(id)
        try validate(plan, store: store, immediate: immediate)
        guard authorized(), !Task.isCancelled else { throw CancellationError() }
        guard var room = room(id) else { throw GroupIssue.stale }
        room.append(plan.message)
        let generation = store.sourceGeneration
        if plan.targets.isEmpty && plan.host == nil {
            try await persist(room, changes: [plan.message], authorized: authorized)
            return
        }
        let key = GroupDraftKey(group: id, topic: plan.message.topic)
        let prepared: GroupHostPreparation?
        if !plan.localActivity, let draftID, let client = claimedClients[draftID], postingDrafts[key]?.first == draftID,
           client.key == key, client.host == plan.host, client.generation == generation,
           canPrepareHost(at: key, claiming: draftID) {
            prepared = claimedClients.removeValue(forKey: draftID)
        } else {
            prepared = nil
        }
        if plan.host != nil && !plan.localActivity {
            for (draft, client) in claimedClients where client.key.group == id {
                retire(claimedClients.removeValue(forKey: draft))
            }
        }
        if typing?.key.group == id { stopPreparing() }
        let queue = queues[id] ?? GroupTurnQueue()
        queues[id] = queue
        // A verified activity snapshot consumes no model slot, even while
        // this conversation has an outstanding question or approved work.
        if !plan.localActivity { queue.register(plan, prepared: prepared) }
        activeDirectories[plan.id] = Set(plan.targets.map { $0.member.directory })
        activePlans[id, default: []].insert(plan.id)
        do { try await persist(room, changes: [plan.message], authorized: authorized) }
        catch {
            finish(id, plan: plan.id)
            throw error
        }
        if let host = plan.host {
            pendingHosts[plan.id] = { [weak self, weak store] in
                guard let self, let store else { return false }
                return authorized() && !store.isQuitting && !self.stopping.contains(plan.id)
                    && store.sourceGeneration == plan.generation && store.workspace.enabledAgents.contains(host.agent)
                    && self.room(id)?.profile.host(in: plan.message.topic) == host
            }
        }
        // Saving a post releases its composer, independently of reply delivery.
        Task { [self, store] in
            defer { finish(id, plan: plan.id) }
            if let host = plan.host, let receipt = plan.message.receipts.first {
                await runHost(host, request: receipt.id, in: plan, store: store)
                return
            }
            await run(plan, store: store, generation: generation, authorized: authorized)
        }
    }

    private func adjacentPosts(to batch: HostBatch, in room: GroupRoom, host: GroupHost, language: String) -> [GroupMessage] {
        guard let last = batch.posts.last, last.replyTo == nil, let start = room.position(last.id) else { return [] }
        var bytes = batch.posts.reduce(0) { $0 + $1.text.utf8.count }
        var additions = [GroupMessage]()
        for post in room.messages[(start + 1)...] where post.topic == last.topic || post.departure != nil {
            bytes += post.text.utf8.count
            guard batch.posts.count + additions.count < GroupHostTurn.batchLimit, bytes <= 6_000,
                  post.addressedHost == host.id, post.replyTo == nil, post.receipts.count == 1,
                  room.profile.discussionMembers.isEmpty || !GroupQuickReply.supports(post.text),
                  post.receipts.first?.phase == .queued, pendingHosts[post.id]?() == true else { break }
            additions.append(post)
        }
        // JSON escaping and member metadata can overflow even a small batch.
        // Leave the first non-fitting post and its successors queued, untouched.
        while let last = additions.last {
            let preceding = batch.posts.map(\.text) + additions.dropLast().map(\.text)
            if GroupHostTurn.accepts(last.text, quoting: nil, in: room.profile, language: language, preceding: preceding) { break }
            additions.removeLast()
        }
        return additions
    }

    private func setHostPhase(_ phase: GroupReceipt.Phase, for posts: [GroupMessage], in room: GroupRoom) async throws {
        var next = room
        let updates = try posts.map { post -> GroupMessage in
            guard let request = post.receipts.first?.id,
                  let updated = next.setPhase(phase, request: request, messageID: post.id) else { throw GroupIssue.stale }
            return updated
        }
        try await persist(next, changes: updates)
    }

    // Sign-in and permission checks precede this callback. Posts that arrived
    // during startup can share the first input without adding a debounce delay.
    private func prepareHost(_ host: GroupHost, plan: GroupPlan, store: AppStore,
                             batch: HostBatch, followUp: CodexGroupFollowUp?) async throws -> String {
        let id = plan.groupID
        await waitForWrite(id)
        guard batch.turn == nil, !Task.isCancelled, issue == nil,
              let task = hostTurns[plan.id], !task.isCancelled, pendingHosts[plan.id]?() == true,
              let room = room(id), room.position(plan.id) != nil else { throw CancellationError() }
        guard GroupQuota.decision(for: host.agent, store: store, model: host.model) != true else {
            throw GroupIssue.quota
        }
        func compose(adding additions: [GroupMessage], in snapshot: GroupRoom) async throws -> GroupHostTurn.Prepared {
            for post in additions { hostTurns[post.id] = task }
            batch.posts += additions
            try await setHostPhase(.sending, for: batch.turn == nil ? batch.posts : additions, in: snapshot)
            guard let last = batch.posts.last, let saved = self.room(id) else { throw GroupIssue.stale }
            let turn = GroupHostTurn(host: host, post: last, room: saved, store: store, shelf: self,
                                     preceding: Array(batch.posts.dropLast()))
            batch.turn = turn
            let text = try await turn.prepare(in: saved, language: plan.language)
            guard !Task.isCancelled, !task.isCancelled, issue == nil,
                  batch.posts.allSatisfy({ pendingHosts[$0.id]?() == true }) else { throw CancellationError() }
            return text
        }
        let initial = adjacentPosts(to: batch, in: room, host: host, language: plan.language)
        var prepared = try await compose(adding: initial, in: room)
        // A correction can commit while we check native activity. Take one
        // last snapshot without waiting for the next post or an active write.
        if !locked.contains(id), let latest = self.room(id), latest.messages.count > room.messages.count {
            let late = adjacentPosts(to: batch, in: latest, host: host, language: plan.language)
            if !late.isEmpty { prepared = try await compose(adding: late, in: latest) }
        }
        // Sample only after login, persistence and the last opportunity to merge
        // corrections. No suspension between checking the post and handing it off.
        let text: String
        if batch.posts.count == 1, plan.message.replyTo == nil, !locked.contains(id),
           self.room(id)?.latestPost(in: plan.message.topic) == plan.id,
           let query = GroupHostFacts.Question(plan.message.text),
           let snapshot = GroupHostFacts.observation(query, store: store, now: Date()),
           let answer = prepared.answering(with: snapshot, language: plan.language) {
            batch.suppliedSnapshot = true
            batch.finishedChecks = true
            text = answer
        } else {
            text = prepared.text
        }
        batch.inputReleased = true
        if let request = plan.message.receipts.first?.id {
            queues[id]?.submitted(request, posts: batch.posts.map(\.id), notify: batch.suppliedSnapshot ? nil : followUp.map { input in
                { input.notify() }
            })
        }
        return text
    }

    // Only an adjacent, still-authorized ordinary post may amend a live turn.
    // Freeze member numbering: a changed roster or status requires a fresh prompt.
    private func amendment(_ plan: GroupPlan, batch: HostBatch, store: AppStore) async throws -> String? {
        let id = plan.groupID
        await waitForWrite(id)
        guard !Task.isCancelled, issue == nil, batch.inputReleased,
              batch.requested.isEmpty, !batch.finishedChecks,
              let first = batch.turn, let task = hostTurns[plan.id], !task.isCancelled,
              batch.posts.allSatisfy({ pendingHosts[$0.id]?() == true }), let room = room(id),
              GroupQuota.decision(for: first.host.agent, store: store, model: first.host.model) != true else { return nil }
        let additions = adjacentPosts(to: batch, in: room, host: first.host, language: plan.language)
        guard let last = additions.last else { return nil }
        let revised = GroupHostTurn(host: first.host, post: last, room: room, store: store, shelf: self,
                                    preceding: batch.posts + additions.dropLast())
        guard revised.roster.map(\.id) == first.roster.map(\.id), revised.seats == first.seats else { return nil }
        // The server acknowledges each supplement before it requests another.
        // Only this latest addition can still be rejected and queued separately.
        batch.beforeAmendment = first
        batch.turn = revised
        batch.posts += additions
        for post in additions { hostTurns[post.id] = task }
        try await setHostPhase(.sending, for: additions, in: room)
        let input = try await revised.supplement(additions, in: room)
        guard !Task.isCancelled, !task.isCancelled, issue == nil,
              batch.posts.allSatisfy({ pendingHosts[$0.id]?() == true }) else { throw CancellationError() }
        if let request = plan.message.receipts.first?.id {
            queues[id]?.amended(request, posts: batch.posts.map(\.id))
        }
        return input
    }

    // Never infer rejection from a disconnect, cancellation or malformed reply.
    // Only an explicit rejection can put the saved follow-up back in the queue.
    private func requeueAmendment(_ plan: GroupPlan, batch: HostBatch) async throws {
        let id = plan.groupID
        await waitForWrite(id)
        guard let initial = batch.beforeAmendment, let room = room(id), issue == nil,
              !Task.isCancelled, batch.posts.allSatisfy({ pendingHosts[$0.id]?() == true })
        else { throw CancellationError() }
        let rejected = Array(batch.posts.dropFirst(initial.preceding.count + 1))
        try await setHostPhase(.queued, for: rejected, in: room)
        for post in rejected { hostTurns[post.id] = nil }
        batch.posts = initial.preceding + [initial.post]
        batch.turn = initial
        batch.beforeAmendment = nil
        if let request = plan.message.receipts.first?.id {
            queues[id]?.submitted(request, posts: batch.posts.map(\.id))
        }
    }

    // Calls share the original cancellation, source generation, topic and membership.
    // Never append a partial answer, a call or its raw result to conversation history.
    private func answerHost(_ response: String, batch: HostBatch, plan: GroupPlan, store: AppStore) async throws -> String {
        guard let turn = batch.turn, !batch.finishedChecks, batch.inputReleased,
              let answer = GroupArrangement.hostAnswer(response, memberCount: turn.roster.count),
              !answer.calls.isEmpty else { throw GroupIssue.invalid }
        let calls = answer.calls
        let action = calls.contains(where: GroupHostTools.isOperation)
        let sensitive = calls.contains(where: GroupHostTools.isSensitive)
        // A correction can be durable even when the client could not accept it
        // mid-turn. Never use an earlier grant after a newer post in this topic.
        let authorized: GroupHostTools.Authorized = { [self] in
            guard !Task.isCancelled, issue == nil, let room = room(plan.groupID),
                  !(action || sensitive) || room.latestPost(in: turn.post.topic) == turn.post.id,
                  room.profile.discussionMembers == turn.roster,
                  batch.posts.allSatisfy({ pendingHosts[$0.id]?() == true }) else { return false }
            return turn.sessions.allSatisfy { store.groupCandidate($0.id)?.sourceFile == $0.sourceFile }
        }
        guard authorized() else { throw CancellationError() }
        let second = !batch.requested.isEmpty
        let repeatCall = calls.enumerated().contains { index, call in
            batch.requested.contains(call) || calls.prefix(index).contains(call)
        }
        // A profile lookup may supply an ID for a visibly approved change.
        // External or private content must never initiate another call.
        // Shared member answers may inform a further lookup, never a change.
        let blocked = action && calls.count != 1 || repeatCall ||
            (action && batch.requested.contains { $0.action == "reports" }) ||
            (second && calls.contains { ["web.search", "open", "refresh"].contains($0.action) })
        batch.finishedChecks = true
        batch.requested += calls
        let evidence: [GroupHostObservation]
        if blocked {
            evidence = [GroupHostObservation("request", error: "Not executed. Answer using the available results.")]
        } else {
            evidence = try await GroupHostTools.check(calls, turn: turn, store: store, authorized: authorized)
        }
        let finish = blocked || action || second || sensitive
        guard authorized(), let current = room(plan.groupID) else { throw CancellationError() }
        let refreshed = GroupHostTurn(host: turn.host, post: turn.post, room: current, store: store,
                                      shelf: self, preceding: turn.preceding)
        let next = try await refreshed.report(evidence, finish: finish)
        guard authorized() else { throw CancellationError() }
        guard GroupQuota.decision(for: turn.host.agent, store: store, model: turn.host.model) != true else {
            throw GroupIssue.quota
        }
        batch.finishedChecks = finish
        batch.hasPrivateResult = sensitive && evidence.contains { $0.result != nil }
        return next
    }

    private func runHost(_ host: GroupHost, request: UUID, in plan: GroupPlan, store: AppStore) async {
        let id = plan.groupID
        guard let queue = queues[id] else { return }
        let batch = HostBatch(plan.message)
        let followUp = host.agent == .codex && plan.message.replyTo == nil ? CodexGroupFollowUp(
            maximumSupplements: GroupHostTurn.batchLimit - 1, prepare: { [self] in
            try await amendment(plan, batch: batch, store: store)
        }, rejected: { [self] in
            try await requeueAmendment(plan, batch: batch)
        }) : nil
        let opening = GroupHostOpening(prepare: { [self] in
            try await prepareHost(host, plan: plan, store: store, batch: batch, followUp: followUp)
        }, open: { [self] prepare in
            Task { [self] in
                @MainActor func check() throws {
                    try Task.checkCancellation()
                    guard self.issue == nil, self.pendingHosts[plan.id]?() == true else { throw CancellationError() }
                    guard GroupQuota.decision(for: host.agent, store: store, model: host.model) != true else {
                        throw GroupIssue.quota
                    }
                }
                try check()
                let lookup: GroupHostLookup = { [self] response in
                    try await self.answerHost(response, batch: batch, plan: plan, store: store)
                }
                if let prepared = queue.preparation(for: request) {
                    if let reply = try await prepared.use(prepare: prepare, lookup: lookup) { return reply }
                    try check()
                } else if host.agent == .antigravity, let retiring = self.retiringClient {
                    await retiring.value
                    try check()
                }
                return try await self.hostReply(host, prepare, followUp, lookup)
            }
        })
        let acquired = plan.localActivity ? true : await queue.acquire(request, opening: opening)
        defer {
            for post in batch.posts { hostTurns[post.id] = nil }
            if !plan.localActivity { queue.finish(request) }
        }
        func permitted() -> Bool {
            acquired && !Task.isCancelled && batch.posts.allSatisfy { pendingHosts[$0.id]?() == true } &&
                (!batch.hasPrivateResult || room(id)?.latestPost(in: plan.message.topic) == batch.posts.last?.id)
        }
        await waitForWrite(id)
        // An earlier invocation may already have answered this post.
        guard issue == nil, room(id)?.message(plan.id)?.receipts.first?.phase == .queued else { return }
        var result: GroupReceipt.Phase = .skipped
        var answer: GroupMessage?
        if permitted() {
            do {
                if plan.localActivity {
                    guard let current = room(id) else { throw GroupIssue.stale }
                    let turn = GroupHostTurn(host: host, post: plan.message, room: current, store: store, shelf: self)
                    let checked = try await turn.checkedSeats()
                    guard permitted(), let latest = room(id), latest.profile.discussionMembers == turn.roster,
                          turn.sessions.allSatisfy({ store.groupCandidate($0.id)?.sourceFile == $0.sourceFile }),
                          let text = GroupQuickReply.answer(plan.message.text, seats: checked, language: plan.language)
                    else { throw CancellationError() }
                    answer = GroupMessage(topic: plan.message.topic, text: text, replyTo: plan.id)
                    answer?.host = host
                    answer?.hostRecall = .excluded
                } else {
                    guard GroupQuota.decision(for: host.agent, store: store, model: host.model) != true else {
                        throw GroupIssue.quota
                    }
                    let task = opening.start()
                    hostTurns[plan.id] = task
                    let response = try await task.value
                    guard permitted(), let turn = batch.turn else { throw CancellationError() }
                    let reply = try turn.answer(response)
                    if batch.suppliedSnapshot, reply.proposal != nil { throw GroupIssue.invalid }
                    answer = reply
                    // Live observations belong to this turn only. A later
                    // question should use a fresh check, never stale data.
                    answer?.hostRecall = batch.recall
                }
                result = .replied
            } catch is CancellationError { result = batch.inputReleased ? .ended : .skipped }
            catch GroupIssue.quota { result = .exhausted }
            catch GroupIssue.context { result = .oversized }
            catch { result = batch.beforeAmendment == nil ? .failed : .uncertain }
        }
        await waitForWrite(id)
        guard var latest = room(id), issue == nil else { return }
        if !permitted() {
            result = batch.inputReleased ? .ended : .skipped
            answer = nil
        } else if let proposal = answer?.proposal, !proposal.matches(latest.profile) ||
                  proposal.parts.contains(where: { part in
                      guard let member = latest.profile.member(part.memberID) else { return true }
                      return departures[id]?.contains(member.id) == true || session(member, store: store) == nil
                  }) {
            result = .unavailable
            answer = nil
        }
        var changes = [GroupMessage]()
        for post in batch.posts {
            guard let token = post.receipts.first?.id,
                  let entry = latest.setPhase(result, request: token, messageID: post.id) else { return }
            changes.append(entry)
        }
        if let answer { latest.append(answer); changes.append(answer) }
        do {
            let publishing = answer != nil
            try await persist(latest, changes: changes) { !publishing || permitted() }
        } catch is CancellationError {
            // Consent may change while encoding the answer. Keep the saved
            // posts, discard the proposal and leave no receipt pending.
            await waitForWrite(id)
            guard var stopped = room(id) else { return }
            let updates = batch.posts.compactMap { post -> GroupMessage? in
                guard let token = post.receipts.first?.id else { return nil }
                return stopped.setPhase(.ended, request: token, messageID: post.id)
            }
            if !updates.isEmpty { try? await persist(stopped, changes: updates) }
        } catch { return }
    }

    private func run(_ plan: GroupPlan, store: AppStore, generation: Int,
                     authorized: @escaping @MainActor () -> Bool) async {
        if let sequence = plan.sequence, sequence.hasExplicitOrder {
            await runAssignments(sequence, in: plan, store: store, generation: generation, authorized: authorized)
            return
        }
        // Register all independent readers with the same queue. It already
        // limits active clients and orders turns per session. Counting waiters
        // here as well would strand a free session behind busy members.
        if plan.parallelDiscussion {
            await withTaskGroup(of: Void.self) { group in
                for index in plan.targets.indices {
                    group.addTask {
                        _ = await self.runTarget(index, in: plan, store: store, generation: generation,
                                                 authorized: authorized)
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

    private func runAssignments(_ sequence: GroupProposal, in plan: GroupPlan, store: AppStore, generation: Int,
                                authorized: @escaping @MainActor () -> Bool) async {
        let id = plan.groupID
        let prerequisites = plan.targets.indices.map { sequence.prerequisites(for: $0) }
        var pending = Set(plan.targets.indices)
        var committed = [Int: GroupMessage]()
        await withTaskGroup(of: (Int, GroupMessage?).self) { tasks in
            while issue == nil && !stopping.contains(plan.id) && generation == store.sourceGeneration &&
                    !store.isQuitting && !Task.isCancelled && authorized() {
                for index in plan.targets.indices where pending.contains(index) {
                    let sources = prerequisites[index]
                    guard sources.allSatisfy({ committed[$0] != nil }) else { continue }
                    pending.remove(index)
                    let inputs = committed.filter { sources.contains($0.key) }
                    tasks.addTask {
                        let answer = await self.runTarget(index, in: plan, store: store, generation: generation,
                                                          authorized: authorized, inputs: inputs)
                        return (index, answer)
                    }
                }
                // A child returns an answer only after its receipt and message
                // commit together. Release its dependents without a round barrier.
                guard let (index, answer) = await tasks.next() else { break }
                committed[index] = answer
            }
        }
        // No successful path remains to these steps. Settle their receipts
        // together without acquiring a client or advancing a later post.
        guard !pending.isEmpty else { return }
        await waitForWrite(id)
        guard issue == nil, var latest = room(id) else { return }
        for index in pending {
            _ = latest.setPhase(.skipped, request: plan.targets[index].id, messageID: plan.id)
        }
        if let entry = latest.message(plan.id) { try? await persist(latest, changes: [entry]) }
    }

    private func runTarget(_ index: Int, in plan: GroupPlan, store: AppStore, generation: Int,
                           authorized: @MainActor () -> Bool, previous: String? = nil,
                           replies: [GroupMessage] = [], inputs: [Int: GroupMessage] = [:]) async -> GroupMessage? {
        let target = plan.targets[index]
        let id = plan.groupID
        let explicitOrder = plan.sequence?.hasExplicitOrder == true
        guard let queue = queues[id] else { return nil }
        let acquired = await queue.acquire(target.id)
        defer { queue.finish(target.id) }
        func permitted() -> Bool {
            acquired && authorized() && generation == store.sourceGeneration && !store.isQuitting &&
            !Task.isCancelled && !stopping.contains(plan.id)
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
                if explicitOrder, let sequence = plan.sequence {
                    let prompt = try sequence.prompt(plan.goal, at: index, inputs: inputs.mapValues(\.text), language: plan.language)
                    delivery = (prompt, sequence.prerequisites(for: index).compactMap { inputs[$0]?.id })
                } else {
                    delivery = try GroupConversation.delivery(target.prompt, replies: replies, language: plan.language)
                }
            } catch {
                guard let failed = current.setPhase(.handoff, request: target.id, messageID: plan.id) else { return nil }
                do { try await persist(current, changes: [failed]) } catch { return nil }
                if !explicitOrder { stopAfterCurrent(id, plan: plan.id) }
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
                    if !explicitOrder, let sequence = plan.sequence, index > 0 {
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
        // A native turn with no verifiable outcome may have made changes.
        // Stop before yielding for another write, so no new branch starts.
        if explicitOrder && [.uncertain, .ended, .failed, .oversized].contains(result) {
            stopAfterCurrent(id, plan: plan.id)
        }
        await waitForWrite(id)
        guard var latest = room(id), issue == nil else { return nil }
        if answer != nil && (latest.profile.member(member.id) == nil ||
                             session(member, store: store)?.sourceFile != target.source) {
            answer = nil
            result = .uncertain
            if explicitOrder { stopAfterCurrent(id, plan: plan.id) }
        }
        guard let entry = latest.setPhase(result, request: target.id, messageID: plan.id, quiet: quiet) else { return nil }
        var changes = [entry]
        if let answer { latest.append(answer); changes.append(answer) }
        do { try await persist(latest, changes: changes) } catch { return nil }
        // Preserve the original stop-on-failure behavior of serial plans.
        let incompleteDiscussion = plan.discussion != nil && [.ended, .failed, .oversized].contains(result)
        if !explicitOrder, !plan.parallelDiscussion,
           result == .uncertain || incompleteDiscussion || (plan.sequence != nil && result != .replied) {
            stopAfterCurrent(id, plan: plan.id)
        }
        return answer
    }
}

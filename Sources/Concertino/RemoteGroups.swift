import Combine
import ConcertinoCore
import CryptoKit
import Foundation

private func remoteMotif(_ value: Int) -> Int? { (0..<12).contains(value) ? value : nil }

/// A remote room is one group topic. Never consult or change the Mac's
/// selected topic, editor, private notes, or session transcripts.
@MainActor final class RemoteGroups {
    private let injected: GroupShelf?
    private weak var owner: AppStore?
    private var generation = -1
    private var epoch = 0
    private var rooms = [String: GroupDraftKey]()
    private var seen = [String: Roster]()
    private var cursors = [String: (message: UUID, end: Int)]()
    private var active = [UUID: Request]()

    private final class Request {
        let room: String
        let group: UUID
        let plan: UUID
        var stopped = false
        var revoked = false

        init(room: String, plan: GroupPlan) {
            self.room = room
            group = plan.groupID
            self.plan = plan.id
        }
    }

    init() { injected = nil }
    init(shelf: GroupShelf) { injected = shelf }

    func reset() {
        owner = nil
        generation = -1
        epoch &+= 1
        rooms.removeAll()
        seen.removeAll()
        cursors.removeAll()
        active.removeAll()
    }

    // Stable across relaunches and renames. Only group journal UUIDs enter
    // room handles. Knowing a handle cannot reopen a cleared library.
    private func handle(_ value: String) -> String {
        let digest = SHA256.hash(data: Data("Concertino.group.v1/\(value)".utf8))
        return "g" + Data(digest.prefix(18)).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
    }

    // A device reviewing an old roster cannot silently redirect its typed
    // mention while another device is refreshing the same topic.
    private struct Roster {
        let members: [GroupMember]
        let smart: Bool
        let sources: [UUID: URL]
        let revision = UUID()

        func matches(_ other: Self) -> Bool {
            smart == other.smart && sources == other.sources &&
                members.elementsEqual(other.members) { $0.sameAssignment(as: $1) }
        }
    }

    private struct Audience {
        let room: GroupRoom
        let roster: Roster
        let available: Set<UUID>

        @MainActor init(_ room: GroupRoom, shelf: GroupShelf, store: AppStore) {
            self.room = room
            var sources = [UUID: URL]()
            for member in room.profile.members {
                sources[member.id] = shelf.session(member, store: store)?.sourceFile
            }
            roster = Roster(members: room.profile.members, smart: room.profile.smart, sources: sources)
            available = Set(sources.keys)
        }

        var members: [GroupMember] {
            room.profile.members.filter { $0.participation != .paused && available.contains($0.id) }
        }

        // The complete exchange must be confirmed for this membership.
        // In particular a successful first step never discloses a failed
        // or interrupted handoff, and rejoining cannot restore old access.
        func visible(_ entry: GroupMessage) -> Bool {
            let request: GroupMessage
            if let author = entry.author {
                guard let parent = entry.replyTo.flatMap(room.message), parent.topic == entry.topic,
                      parent.receipts.contains(where: { $0.memberID == author.id }),
                      room.profile.member(author.id)?.sessionID == author.sessionID else { return false }
                request = parent
            } else {
                request = entry
            }
            guard let index = room.position(request.id), !request.receipts.isEmpty else { return false }
            return request.receipts.allSatisfy {
                guard $0.phase == .replied, available.contains($0.memberID),
                      let member = room.profile.member($0.memberID) else { return false }
                return member.joinedAfter <= index
            }
        }

        func proposal(in topic: UUID?) -> GroupMessage? {
            guard let response = room.lastReply(topic: topic), let proposal = response.proposal,
                  proposal.matches(room.profile), visible(response),
                  proposal.parts.allSatisfy({ available.contains($0.memberID) }),
                  let parent = response.replyTo.flatMap(room.message) else { return nil }
            // An execution preview includes the planner's original quote.
            if let id = parent.replyTo {
                guard let quote = room.message(id), quote.topic == topic, visible(quote) else { return nil }
            }
            return response
        }
    }

    func spaces(in store: AppStore) -> [RemoteLibrary.Space] {
        if owner !== store || generation != store.sourceGeneration {
            reset()
            owner = store
            generation = store.sourceGeneration
        }
        let shelf = injected ?? store.groups
        rooms.removeAll(keepingCapacity: true)
        guard shelf.ready, shelf.issue == nil else { return [] }
        // Native session listings share this same frame and use 320 KiB.
        let encoder = JSONEncoder()
        var budget = 176 * 1024
        var result = [RemoteLibrary.Space]()
        for room in shelf.rooms {
            let space = handle("space/\(room.id)")
            let header = RemoteLibrary.Space(id: space, title: room.profile.title, group: true, rooms: [])
            guard let cost = try? encoder.encode(header).count, budget > cost + 1 else { break }
            budget -= cost + 1
            let audience = Audience(room, shelf: shelf, store: store)
            var latest = [UUID?: GroupMessage]()
            for message in room.messages.reversed() where latest[message.topic] == nil && audience.visible(message) {
                latest[message.topic] = message
                if latest.count > room.profile.topics.count { break }
            }
            let writable = !audience.members.isEmpty
            let running = shelf.activePlans[room.id].flatMap(room.message)
            var topics = [RemoteRoom]()
            for offset in 0...room.profile.topics.count where offset > 0 || room.profile.hasMainConversation {
                let item = offset == 0 ? nil : room.profile.topics[offset - 1]
                let topic = item?.id
                let id = handle("room/\(room.id)/\(topic?.uuidString ?? "main")")
                let last = latest[topic]
                let row = RemoteRoom(id: id, title: item?.title ?? store.language.text("Main conversation"),
                                     kind: .group, updated: last?.date, writable: writable, newChat: false,
                                     preview: last.flatMap { RemoteRoom.excerpt($0.preview) },
                                     active: running.map { $0.topic == topic } ?? false,
                                     needsReview: audience.proposal(in: topic) != nil, isMain: topic == nil,
                                     motif: remoteMotif(room.profile.motif))
                guard let size = try? encoder.encode(row).count, budget > size + 1 else { break }
                budget -= size + 1
                topics.append(row)
                rooms[id] = .init(group: room.id, topic: topic)
                if seen[id] == nil { seen[id] = audience.roster }
            }
            guard !topics.isEmpty else { break }
            result.append(.init(id: space, title: room.profile.title, group: true, rooms: topics))
        }
        seen = seen.filter { rooms[$0.key] != nil }
        return result
    }

    private func resolve(_ id: String, store: AppStore) throws -> (GroupShelf, GroupRoom, UUID?) {
        guard owner === store, generation == store.sourceGeneration else { throw RemoteProblem.stale }
        let shelf = injected ?? store.groups
        guard shelf.ready, shelf.issue == nil else { throw RemoteProblem.offline }
        guard let address = rooms[id], let room = shelf.room(address.group),
              room.profile.contains(topic: address.topic) else { throw RemoteProblem.notFound }
        return (shelf, room, address.topic)
    }

    private func avatarKey(_ member: GroupMember, in group: UUID) -> String {
        handle("avatar/\(group)/\(member.id)")
    }

    // A member handle is accepted only within its original, still visible group.
    // Changing an avatar never starts a turn or consumes an approval ticket.
    func changeMotif(room id: String, member: String?, from: Int, to: Int, store: AppStore,
                     authorized: @MainActor () -> Bool) async -> RemoteReply {
        guard authorized() else { return .error(.readOnly) }
        guard id.utf8.count <= 128, (member?.utf8.count ?? 0) <= 128,
              remoteMotif(from) != nil, remoteMotif(to) != nil else { return .error(.invalid) }
        do {
            let (shelf, room, _) = try resolve(id, store: store)
            let audience = Audience(room, shelf: shelf, store: store)
            guard let roster = seen[id], roster.matches(audience.roster) else { throw RemoteProblem.stale }
            let target = try member.map { key in
                guard let person = audience.members.first(where: { avatarKey($0, in: room.id) == key })
                else { throw RemoteProblem.stale }
                return person.id
            }
            let start = epoch
            try await shelf.setMotif(to, in: room.id, member: target, replacing: from) {
                guard authorized(), !Task.isCancelled, start == self.epoch, store.installation == nil,
                      let (_, current, _) = try? self.resolve(id, store: store) else { return false }
                return roster.matches(Audience(current, shelf: shelf, store: store).roster)
            }
            guard authorized(), start == epoch else { throw RemoteProblem.readOnly }
            return try await page(id, before: nil, known: nil, store: store)
        } catch {
            return .error(authorized() ? Self.problem(error) : .readOnly)
        }
    }

    func page(_ id: String, before: String?, known: String?, store: AppStore) async throws -> RemoteReply {
        let (shelf, room, topic) = try resolve(id, store: store)
        let audience = Audience(room, shelf: shelf, store: store)
        let proposal = audience.proposal(in: topic)?.id
        let members = audience.members
        guard members.count <= 24, members.allSatisfy({ GroupMember.valid($0.alias) }) else { throw RemoteProblem.invalid }
        let participants = members.map {
            RemotePage.Participant(name: $0.alias, motif: remoteMotif($0.motif), agent: $0.agent.name,
                                   avatarKey: avatarKey($0, in: room.id))
        }
        let running = shelf.activePlans[room.id].flatMap(room.message).map { $0.topic == topic } ?? false
        var index = room.messages.count - 1
        var offset: Int?
        if let before {
            guard let anchor = cursors[before], handle("cursor/\(id)/\(anchor.message)/\(anchor.end)") == before,
                  let position = room.position(anchor.message), room.messages[position].topic == topic,
                  room.messages[position].text.utf8.count >= anchor.end,
                  audience.visible(room.messages[position]) else { throw RemoteProblem.stale }
            index = position
            offset = anchor.end
        }

        var lines = [RemotePage.Line]()
        var older: String?
        // A native reply can exceed a wire frame once encoded. Allow six
        // JSON bytes per input byte and split only at UTF-8 boundaries.
        var remaining = 72 * 1024
        while index >= 0 {
            try Task.checkCancellation()
            let entry = room.messages[index]
            index -= 1
            guard entry.topic == topic, audience.visible(entry) else { continue }
            let bytes = entry.text.utf8
            let end = offset ?? bytes.count
            offset = nil
            var start = max(0, end - remaining)
            if lines.count == 64 || (start > 0 && !lines.isEmpty) { start = end }
            var lower = bytes.index(bytes.startIndex, offsetBy: start)
            while lower < bytes.endIndex, bytes[lower] & 0xc0 == 0x80 {
                lower = bytes.index(after: lower)
                start += 1
            }
            if start < end {
                let upper = bytes.index(bytes.startIndex, offsetBy: end)
                let text = String(decoding: bytes[lower..<upper], as: UTF8.self)
                let person = entry.author.flatMap { author in
                    members.firstIndex { $0.id == author.id && $0.sessionID == author.sessionID }.map { participants[$0] }
                }
                lines.append(.init(id: handle("line/\(id)/\(entry.id)/\(start)"),
                                   name: entry.author?.alias ?? store.language.text("You"), fromMe: entry.author == nil,
                                   text: text, date: entry.date, proposal: proposal == entry.id && start == 0,
                                   motif: person?.motif ?? entry.author.flatMap { remoteMotif($0.motif) },
                                   avatarKey: person?.avatarKey))
                remaining -= end - start
            }
            if start > 0 {
                let cursor = handle("cursor/\(id)/\(entry.id)/\(start)")
                cursors[cursor] = (entry.id, start)
                older = cursor
                break
            }
        }
        let roster = seen[id].flatMap { $0.matches(audience.roster) ? $0 : nil } ?? audience.roster
        let visible = lines.map { $0.id + ($0.proposal ? "+" : "-") }.joined()
        let contentVersion = handle("page/\(id)/\(roster.revision)/\(running)/\(store.language.rawValue)/\(older ?? "")/\(visible)")
        let icons = ([room.profile.motif] + members.map(\.motif)).map(String.init).joined(separator: ",")
        let version = handle("art/\(contentVersion)/\(icons)")
        seen[id] = roster
        if known == version { return .unchanged }
        let reply = RemoteReply.page(.init(version: version, messages: lines.reversed(), older: older,
                                          members: participants.map(\.name), active: running, participants: participants,
                                          groupMotif: remoteMotif(room.profile.motif), contentVersion: contentVersion))
        _ = try RemoteWire.encode(reply)
        return reply
    }

    private static func problem(_ error: Error) -> RemoteProblem {
        if let error = error as? RemoteProblem { return error }
        if error is CancellationError { return .interrupted }
        if error is ReplyCatalog.DesktopIssue { return .offline }
        if error is GroupRouter.PromptError { return .tooLong }
        guard let issue = error as? GroupIssue else { return .failed }
        switch issue {
        case .busy, .occupied, .unavailable: return .busy
        case .quota: return .limited
        case .missing, .stale: return .stale
        case .workSize, .context: return .tooLong
        case .roster: return .noMember
        case .invalid: return .invalid
        case .storage, .inUse: return .offline
        }
    }

    func prepare(room id: String, text: String?, proposal: String?, store: AppStore) async throws -> (RemoteReview, GroupPlan) {
        let (shelf, room, topic) = try resolve(id, store: store)
        guard !shelf.running.contains(room.id), !shelf.workLocked(room.id),
              !store.ensemble.quitting, store.installation == nil else { throw RemoteProblem.busy }
        let audience = Audience(room, shelf: shelf, store: store)
        guard seen[id]?.matches(audience.roster) == true else { throw RemoteProblem.stale }
        let start = epoch
        let lang = store.language
        let plan: GroupPlan
        do {
            switch (text, proposal) {
            case (let text?, nil):
                guard text.utf8.count <= RemoteWire.inputLimit else { throw RemoteProblem.tooLong }
                guard ConversationOutbox.validMessage(text) else { throw RemoteProblem.invalid }
                var draft = GroupDraft()
                draft.replaceText(text, members: room.profile.members)
                if let last = room.lastReply(topic: topic), !audience.visible(last) { draft.declinedQuote = last.id }
                let choice: GroupChoice
                if let request = GroupLongRequest(draft, in: room, available: audience.available, topic: topic) {
                    guard let resolved = await request.resolve(in: room) else { throw RemoteProblem.interrupted }
                    choice = resolved
                } else {
                    choice = GroupChoice.choose(draft, in: room, available: audience.available, topic: topic)
                }
                // Acknowledging a plan never authorizes assignments. The
                // phone must select the explicit proposal in this topic.
                guard choice.ready, !choice.ids.isEmpty, choice.kind != .review,
                      choice.ids.count == 1 || choice.kind == .named else { throw RemoteProblem.noMember }
                plan = try await GroupPlan.prepare(room: room, draft: draft, choice: choice, topic: topic,
                                                   language: lang.rawValue, store: store)
            case (nil, let proposal?):
                guard let entry = audience.proposal(in: topic), handle("line/\(id)/\(entry.id)/0") == proposal
                else { throw RemoteProblem.stale }
                plan = try GroupPlan.execution(for: entry, in: room, language: lang.rawValue, store: store)
            default: throw RemoteProblem.invalid
            }
            for path in Set(plan.targets.filter { $0.member.agent == .antigravity }.map { $0.member.directory }) {
                try Task.checkCancellation()
                _ = try resolve(id, store: store)
                await store.refreshRemoteDesktop(path)
            }
            try Task.checkCancellation()
            _ = try resolve(id, store: store)
            guard start == epoch, audience.roster.matches(Audience(room, shelf: shelf, store: store).roster)
            else { throw RemoteProblem.stale }
            try shelf.validate(plan, store: store)
        } catch { throw Self.problem(error) }

        let tasks = plan.targets.map { target -> RemoteReview.Item in
            let member = target.member
            let agent = [member.agent.name, target.modelTitle, target.options.effort.map(lang.replyEffort),
                         room.profile.usesAnotherProject(member) ? lang.text("Different project") : nil]
                .compactMap { $0 }.joined(separator: " · ")
            let summary = plan.sequence?.parts.first { $0.memberID == member.id }?.task ?? plan.message.text
            return .init(recipient: member.alias, agent: agent, task: target.prompt,
                         summary: summary == target.prompt ? nil : summary, motif: remoteMotif(member.motif),
                         avatarKey: avatarKey(member, in: room.id))
        }
        let review = RemoteReview(ticket: UUID(), tasks: tasks)
        _ = try RemoteWire.encode(RemoteReply.review(review))
        return (review, plan)
    }

    func run(_ plan: GroupPlan, room id: String, id requestID: UUID, store: AppStore,
             authorized: @escaping @MainActor () -> Bool) async throws -> RemoteTurn {
        let (shelf, room, topic) = try resolve(id, store: store)
        guard room.id == plan.groupID, topic == plan.message.topic, !plan.targets.isEmpty,
              plan.generation == generation, room.workRevision == plan.revision,
              seen[id]?.matches(Audience(room, shelf: shelf, store: store).roster) == true else { throw RemoteProblem.stale }
        guard active[requestID] == nil, store.installation == nil, !store.ensemble.quitting else { throw RemoteProblem.busy }
        guard authorized(), !Task.isCancelled else { throw RemoteProblem.locked }
        let request = Request(room: id, plan: plan)
        active[requestID] = request
        defer { if active[requestID] === request { active[requestID] = nil } }

        func result(_ state: RemoteTurn.State, problem: RemoteProblem? = nil, reply: String? = nil) -> RemoteTurn {
            RemoteTurn(id: requestID, room: id, state: state, reply: reply, problem: problem, canStop: false)
        }
        // The shelf owns the native work once it journals the user message.
        // Losing the device may stop future steps, never retry the current one.
        let permitted: @MainActor () -> Bool = { [weak self, weak store] in
            guard !request.revoked, let self, let store, self.active[requestID] === request,
                  self.owner === store, self.generation == store.sourceGeneration,
                  !Task.isCancelled, store.installation == nil, !store.ensemble.quitting, authorized() else {
                request.revoked = true
                return false
            }
            return !request.stopped
        }
        do {
            if store.canCollaborate, permitted() { await store.refreshAgentLoops() }
            for path in Set(plan.targets.filter { $0.member.agent == .antigravity }.map { $0.member.directory }) {
                guard permitted() else { throw CancellationError() }
                await store.refreshRemoteDesktop(path)
            }
            try await shelf.submit(plan, store: store, authorized: permitted)
        } catch {
            if request.revoked { return result(.interrupted, problem: .interrupted) }
            if request.stopped { return result(.stopped) }
            throw Self.problem(error)
        }
        if shelf.activePlans[room.id] == plan.id {
            for await _ in shelf.$running.values {
                if shelf.activePlans[room.id] != plan.id { break }
            }
        }
        guard permitted() || (request.stopped && !request.revoked) else {
            return result(.interrupted, problem: .interrupted)
        }
        guard let latest = shelf.room(room.id), let message = latest.message(plan.id),
              message.receipts.map(\.id) == plan.targets.map(\.id) else { return result(.interrupted, problem: .unknown) }
        for receipt in message.receipts {
            switch receipt.phase {
            case .replied: continue
            case .skipped: return result(.stopped)
            case .queued, .sending, .uncertain: return result(.interrupted, problem: .unknown)
            case .busy: return result(.failed, problem: .busy)
            case .unavailable: return result(.failed, problem: .offline)
            case .exhausted: return result(.failed, problem: .limited)
            case .oversized, .handoff: return result(.failed, problem: .tooLong)
            case .ended, .failed, .settings: return result(.failed, problem: .failed)
            }
        }
        let audience = Audience(latest, shelf: shelf, store: store)
        guard let last = latest.messages.last(where: { $0.topic == topic && $0.replyTo == plan.id }),
              audience.visible(last) else { return result(.interrupted, problem: .stale) }
        let response = result(.completed, reply: last.text)
        // The transcript remains the source of truth for oversized replies.
        return (try? RemoteWire.encode(RemoteReply.turn(response))) == nil ? result(.completed) : response
    }

    func stop(room id: String, id requestID: UUID, store: AppStore) throws {
        guard owner === store, generation == store.sourceGeneration else { throw RemoteProblem.stale }
        guard let request = active[requestID], request.room == id, !request.revoked else { throw RemoteProblem.notFound }
        let shelf = injected ?? store.groups
        request.stopped = true
        if shelf.activePlans[request.group] == request.plan { shelf.stopAfterCurrent(request.group) }
    }
}

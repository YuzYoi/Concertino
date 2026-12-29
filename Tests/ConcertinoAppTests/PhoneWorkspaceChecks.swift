#if DEBUG || CONCERTINO_PORTABLE_TEST
import Combine
import Foundation
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
import XCTest
#endif

@MainActor enum PhoneWorkspaceChecks {
    @MainActor private final class Link: PhoneConnection {
        let first = UUID(), second = UUID()
        var peers: [RemotePeer] = []
        var activeID: UUID?
        var online = true
        var canSend = true
        var reverse = false
        var theme: RemoteLibrary.Theme?
        var colorAgentIcons: Bool?
        var requests: [RemoteQuery] = []
        var hold = false
        var gate: CheckedContinuation<Void, Never>?
        var receipt: RemoteReply = .error(.unknown)
        let ticket = UUID()
        let chat = RemoteRoom(id: "s", title: "Same", kind: .codex, updated: Date(timeIntervalSince1970: 30),
                              writable: true, newChat: false)
        let new = RemoteRoom(id: "new", title: "New", kind: .codex, updated: nil, writable: true, newChat: true)
        var group = RemoteRoom(id: "g", title: "Same", kind: .group, updated: Date(timeIntervalSince1970: 10),
                               writable: true, newChat: false, needsReview: true)

        init() {
            activeID = first
            peers = [first, second].map {
                RemotePeer(id: $0, name: "Mac", secret: Data(), host: "test.invalid", port: 0,
                           alternate: nil, canSend: true, created: .distantPast)
            }
        }

        var library: RemoteLibrary {
            var spaces = [
                RemoteLibrary.Space(id: "a", title: "Same", group: false, rooms: [chat, new]),
                RemoteLibrary.Space(id: "b", title: "Same", group: true, rooms: [group])
            ]
            if reverse { spaces.reverse() }
            return RemoteLibrary(canSend: canSend, spaces: spaces, theme: theme, colorAgentIcons: colorAgentIcons)
        }

        func forget(_ id: UUID) {
            peers.removeAll { $0.id == id }
            if activeID == id { activeID = nil; online = false }
        }

        func release() {
            gate?.resume()
            gate = nil
        }

        func request(_ payload: Data) async throws -> Data {
            let query = try RemoteWire.decode(RemoteQuery.self, from: payload)
            requests.append(query)
            let reply: RemoteReply
            switch query {
            case .library: reply = .library(library)
            case .open(let room, _, let known):
                let version = activeID == first ? "first" : "second"
                let line = RemotePage.Line(id: version, name: "Sam", fromMe: false, text: "Remote",
                                           date: nil, proposal: room == group.id)
                reply = known == version ? .unchanged : .page(.init(version: version, messages: [line],
                    older: nil, members: room == group.id ? ["Sam"] : [], active: false))
            case .send(let room, _, _) where room == group.id, .review(let room, _) where room == group.id:
                reply = .review(.init(ticket: ticket, tasks: [.init(recipient: "Sam", agent: "Codex", task: "Read")]))
            case .send(let room, let id, _), .confirm(let room, let id, _), .stop(let room, let id):
                reply = canSend ? .turn(.init(id: id, room: room, state: .running, reply: nil,
                                              problem: nil, canStop: room == group.id)) : .error(.readOnly)
            case .review: reply = .error(.notFound)
            case .status: reply = receipt
            }
            switch query {
            case .send where hold, .stop where hold:
                hold = false
                await withCheckedContinuation { gate = $0 }
            default: break
            }
            return try RemoteWire.encode(reply)
        }
    }

    private static func until(_ label: String, _ ready: () -> Bool) async throws {
        let limit = ContinuousClock.now.advanced(by: .seconds(3))
        while !ready() {
            guard .now < limit else { throw AppCheckFailure("Phone timed out: \(label)") }
            await Task.yield()
        }
    }

    static func run() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try inbox()
        try pagination()
        try await themes(PhoneArchive(directory: directory.appending(path: "themes")))
        try await recovery(PhoneArchive(directory: directory.appending(path: "receipts")))
        try await confirmation(PhoneArchive(directory: directory.appending(path: "group")))
        try await creation(PhoneArchive(directory: directory.appending(path: "new")))
    }

    private static func themes(_ archive: PhoneArchive) async throws {
        let link = Link(), desk = PhoneWorkspace(archive: archive)
        desk.bind(link, active: true)
        await desk.reload()
        try expect(desk.library != nil && desk.library?.theme == nil, "Older Macs may omit the theme")
        try expect(desk.library?.colorAgentIcons == nil, "Older Macs may omit the icon preference")
        link.colorAgentIcons = true
        link.theme = .mystery
        await desk.reload()
        desk.select(link.group, on: link.first)
        await desk.read()
        try expect(desk.library?.theme == .mystery && desk.library?.colorAgentIcons == true && desk.room?.needsReview == nil,
                   "Invalidating a group preview keeps the Mac theme")
        await desk.reload()
        let current = desk.page
        link.colorAgentIcons = false
        link.theme = .classic
        await desk.reload()
        await desk.read()
        try expect(desk.library?.theme == .classic && desk.library?.colorAgentIcons == false && current != nil && desk.page == current &&
                   link.requests.last == .open(room: link.group.id, before: nil, known: current?.version),
                   "A theme-only change reaches a cached conversation")
        link.online = false
        desk.bind(link, active: true)
        try expect(desk.library == nil, "Disconnecting clears the previous Mac theme")
    }

    private static func pagination() throws {
        func page(_ version: String, _ ids: [String], _ agent: String) -> RemotePage {
            let lines = ids.map {
                RemotePage.Line(id: $0, name: "Sam", fromMe: false, text: $0, date: nil, proposal: false)
            }
            return RemotePage(version: version, messages: lines, older: version, members: ["Sam"], active: false,
                              participants: [.init(name: "Sam", motif: 2, agent: agent)])
        }
        let latest = page("current", ["2", "3"], "Codex")
        let earlier = page("previous", ["1", "2"], "Codex")
        let combined = PhoneWorkspace.merge(latest, earlier, before: latest.older)
        try expect(combined.messages.map(\.id) == ["1", "2", "3"] && combined.version == latest.version &&
                   combined.older == earlier.older && combined.participants == latest.participants,
                   "Older pages retain the latest roster, version and unique line IDs")
        let changed = page("replacement", ["3", "4"], "Antigravity")
        try expect(PhoneWorkspace.merge(combined, changed, before: nil) == changed,
                   "A new participant with the same alias cannot inherit older pages")
    }

    private static func inbox() throws {
        let link = Link()
        let chat = RoomKey(peer: link.first, room: link.chat.id)
        let new = RoomKey(peer: link.first, room: link.new.id)
        let pending = Unfinished(id: UUID(), submitted: "sent", revision: UUID(), newChat: false, confirming: false)
        let recent = Date(timeIntervalSince1970: 40)
        var notes = [new: LocalNote(draft: "next", touched: recent)]
        func rows(_ peer: UUID, issue: RemoteProblem? = nil) -> [InboxEntry] {
            InboxEntry.ordered(link.library, peer: peer, notes: notes, problems: issue.map { [chat: $0] } ?? [:])
        }
        let entries = rows(link.first)
        try expect(entries.map(\.id) == ["g", "new", "s"] && entries[0].needsAttention && entries[1].date == recent,
                   "An older review outranks a new draft and conversation")
        try expect(entries.map(\.spaceID) == ["b", "a", "a"], "Equal display names retain distinct project IDs")
        try expect(rows(link.second).map(\.id) == ["g", "s"], "A new chat draft belongs to just one device")
        link.canSend = false
        try expect(rows(link.first).allSatisfy { !$0.review }, "Read-only devices cannot approve a plan")
        notes[chat] = LocalNote(draft: "sent", revision: pending.revision, pending: pending, touched: .distantPast)
        try expect(notes[chat]?.editableText == "" && notes[chat]?.draft == "sent",
                   "A recoverable submission is not a second editable message")
        notes[chat]?.revision = UUID()
        try expect(notes[chat]?.editableText == "sent" && rows(link.first).first(where: { $0.id == chat.room })?.draft == true,
                   "Retyping identical text intentionally creates a separate draft")
        notes[chat]?.revision = pending.revision
        let uncertain = rows(link.first, issue: .interrupted)
        try expect(uncertain.first?.check == true && !uncertain[0].working && !uncertain[0].draft &&
                   uncertain[0].date == link.chat.updated, "Pending delivery takes priority without a duplicate draft")
        notes[chat]?.draft = "changed"
        try expect(rows(link.first, issue: .unknown).first?.draft == true, "An amended draft remains visible")
        notes[chat] = nil
        link.canSend = true
        link.group.needsReview = false
        try expect(rows(link.first, issue: .unknown).map(\.id) == ["new", "s", "g"],
                   "A resolved review and a stale error both lose priority")
    }

    private static func recovery(_ archive: PhoneArchive) async throws {
        let link = Link(), desk = PhoneWorkspace(archive: archive)
        defer { link.release() }
        let key = RoomKey(peer: link.first, room: link.chat.id)
        try archive.write([key: LocalNote(draft: "old")])
        desk.bind(link, active: true)
        await desk.reload()
        desk.select(link.chat, on: link.first)
        await desk.read()
        try expect(desk.notes[key]?.touched == nil, "Old drafts decode without an invented date")
        desk.edit("send once", in: key)
        let edited = desk.notes[key]?.touched
        link.reverse = true
        await desk.reload()
        try expect(desk.current == key && desk.page?.version == "first" && edited != nil,
                   "Reordering equal names cannot redirect the editor")
        var changes = 0
        let watch = desk.objectWillChange.sink { changes += 1 }
        desk.edit("send once", in: key)
        await desk.read()
        await desk.reload()
        watch.cancel()
        try expect(changes == 0 && desk.notes[key]?.touched == edited, "Unchanged listings and input stay silent")

        link.hold = true
        desk.send(key)
        desk.send(key)
        try await until("held submission") { link.gate != nil }
        guard case .send(_, let id, "send once") = link.requests.last else { throw AppCheckFailure("Expected a send") }
        try expect(try archive.read()[key]?.pending?.id == id &&
                   link.requests.filter { if case .send = $0 { return true }; return false }.count == 1,
                   "Persist an exact receipt before one network submission, including a double tap")
        try expect(desk.notes[key]?.editableText == "", "Submitting releases the composer before the receipt")
        desk.edit("send once", in: key)
        try expect(desk.notes[key]?.editableText == "send once" && desk.notes[key]?.pending?.id == id,
                   "Pasting the original during receipt tracking is a new edit, not a resend")
        desk.edit("next draft", in: key)
        link.online = false
        desk.bind(link, active: true)
        try expect(desk.room == nil && desk.library == nil && desk.page == nil && desk.turns.isEmpty,
                   "Disconnection masks remote data")
        let saved = try archive.read()
        try expect(saved[key]?.pending?.id == id && saved[key]?.draft == "next draft",
                   "Only the receipt and the amended draft survive disconnect")
        link.release()
        link.online = true
        let restored = PhoneWorkspace(archive: archive)
        restored.bind(link, active: true)
        let count = link.requests.count
        let monitor = Task { await restored.monitor() }
        defer { monitor.cancel() }
        try await until("status-first reconnect") { restored.library != nil }
        monitor.cancel()
        await monitor.value
        try expect(Array(link.requests.dropFirst(count)) == [.status(id: id), .library],
                   "Reconnect checks the receipt before the library and never replays a send")
        restored.select(link.chat, on: link.first)
        await restored.read()
        restored.acknowledge(key, id: UUID())
        try expect(!restored.writable(key) && restored.problems[key] == .unknown, "Only the matching ID can unlock delivery")
        link.receipt = .turn(.init(id: id, room: key.room, state: .interrupted, reply: nil, problem: nil, canStop: false))
        await restored.check(key)
        try expect(!restored.writable(key) && restored.problems[key] == .interrupted, "An interrupted turn needs verification")
        restored.acknowledge(key, id: id)
        try expect(restored.writable(key) && restored.notes[key]?.draft == "next draft" &&
                   restored.notes[key]?.touched == saved[key]?.touched, "Acknowledgement never changes unsent text or its date")
        link.activeID = link.second
        restored.bind(link, active: true)
        await restored.reload()
        restored.select(link.chat, on: link.second)
        await restored.read()
        restored.edit("old editor", in: key)
        let other = RoomKey(peer: link.second, room: key.room)
        restored.edit("second", in: other)
        restored.forget(link.first)
        let kept = try archive.read()
        try expect(kept[key] == nil && kept[other]?.draft == "second" && restored.page?.version == "second",
                   "Forget only the selected device, even for identical handles")
    }

    private static func confirmation(_ archive: PhoneArchive) async throws {
        let link = Link(), desk = PhoneWorkspace(archive: archive)
        defer { link.release() }
        let key = RoomKey(peer: link.first, room: link.group.id)
        desk.bind(link, active: true)
        await desk.reload()
        desk.select(link.group, on: link.first)
        await desk.read()
        desk.edit("@Sam", in: key)
        link.hold = true
        desk.send(key)
        try await until("group preview") { link.gate != nil }
        link.online = false
        desk.bind(link, active: true)
        link.release()
        link.online = true
        desk.bind(link, active: true)
        await desk.reload()
        await desk.read()
        try expect(desk.writable(key) && desk.approval == nil && desk.notes[key]?.pending == nil &&
                   desk.notes[key]?.draft == "@Sam", "A lost preview needs no receipt or automatic execution")
        desk.send(key)
        try await until("new preview") { desk.approval != nil }
        guard let approval = desk.approval, case .send(_, let preview, _) = link.requests.last else {
            throw AppCheckFailure("Missing group review")
        }
        desk.confirm(approval)
        desk.confirm(approval)
        try await until("confirmed plan") { desk.turns[key]?.canStop == true }
        guard let id = desk.notes[key]?.pending?.id else { throw AppCheckFailure("Missing execution ID") }
        let confirms = link.requests.filter { if case .confirm = $0 { return true }; return false }
        try expect(id != preview && confirms == [.confirm(room: key.room, id: id, ticket: link.ticket)],
                   "A double tap confirms the exact plan once under a distinct ID")
        link.hold = true
        desk.stop(key)
        desk.stop(key)
        try await until("unconfirmed stop") { link.gate != nil }
        try expect(desk.notes[key]?.pending?.stopRequested == false, "A stop in flight cannot suppress a future retry")
        link.release()
        try await until("confirmed stop") { desk.notes[key]?.pending?.stopRequested == true }
        try expect(link.requests.filter { $0 == .stop(room: key.room, id: id) }.count == 1, "Stop taps coalesce")
        link.receipt = .turn(.init(id: id, room: key.room, state: .completed,
                                  reply: "Not authorized by the group page", problem: nil, canStop: false))
        await desk.check(key)
        try expect(desk.notes[key] == nil && desk.turns[key]?.reply == nil, "Group receipt bodies never refill the transcript")
    }

    private static func creation(_ archive: PhoneArchive) async throws {
        enum Scenario: CaseIterable { case continuous, switched, occupied }
        for scenario in Scenario.allCases {
            let link = Link(), desk = PhoneWorkspace(archive: archive)
            let key = RoomKey(peer: link.first, room: link.new.id)
            let destination = RoomKey(peer: link.first, room: link.chat.id)
            if scenario == .occupied { try archive.write([destination: LocalNote(draft: "separate")]) }
            desk.bind(link, active: true)
            await desk.reload()
            desk.select(link.new, on: link.first)
            desk.edit("first", in: key)
            desk.send(key)
            try await until("new chat submitted") { desk.turns[key]?.state == .running }
            guard let id = desk.notes[key]?.pending?.id else { throw AppCheckFailure("Missing new conversation ID") }
            desk.edit("second", in: key)
            let edited = desk.notes[key]?.touched
            if scenario == .switched {
                desk.select(link.group, on: link.first)
                desk.select(link.new, on: link.first)
            }
            link.receipt = .turn(.init(id: id, room: destination.room, state: .completed,
                                      reply: nil, problem: nil, canStop: false))
            await desk.check(key)
            let expected = scenario == .continuous ? destination : key
            let saved = try archive.read()
            try expect(desk.current == expected && saved.count == (scenario == .occupied ? 2 : 1) &&
                       saved[expected]?.draft == "second" &&
                       saved[expected]?.touched == edited && saved[expected]?.pending == nil,
                       "Only the uninterrupted new-chat editor follows its own completed receipt")
            if scenario == .occupied {
                try expect(saved[destination]?.draft == "separate", "Never overwrite an existing destination draft")
            }
            try expect(link.requests.filter { if case .send = $0 { return true }; return false }.count == 1,
                       "A follow-up draft is never sent automatically")
        }
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class PhoneWorkspaceTests: XCTestCase {
    @MainActor func testPhoneWorkspace() async throws { try await PhoneWorkspaceChecks.run() }
}
#endif
#endif

import Foundation
import os
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import Concertino
#endif

#if DEBUG || CONCERTINO_PORTABLE_TEST
/// Exercise the real TLS link and application dispatcher. The credentials,
/// journal, library and only possible delivery target are all synthetic.
@MainActor enum RemoteControlChecks {
    private struct Vault: RemoteVault {
        private let peers = OSAllocatedUnfairLock(initialState: [RemotePeer]())
        func load() -> [RemotePeer] { peers.withLock { $0 } }
        func save(_ value: [RemotePeer]) { peers.withLock { $0 = value } }
    }

    private static func wait(_ label: String, until done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !done() {
            guard ContinuousClock.now < deadline else { throw AppCheckFailure(label) }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    private static func ask(_ phone: RemoteClient, _ query: RemoteQuery) async throws -> RemoteReply {
        let bytes = try await phone.request(RemoteWire.encode(query))
        return try RemoteWire.decode(RemoteReply.self, from: bytes)
    }

    private static func pair(_ phone: RemoteClient, to host: RemoteHost, name: String) async throws -> UUID {
        host.offer(name: "Studio Mac", alternate: nil)
        try await wait("Offer loopback pairing") { host.invitation != nil }
        guard let offer = host.invitation, offer.contains("|127.0.0.1|") else { throw AppCheckFailure("Nonlocal fixture") }
        phone.pair(offer, name: name)
        try await wait("Verify the encrypted connection") { host.code?.count == 6 && phone.code == host.code }
        try expect((try? await ask(phone, .library)) == nil, "A matching code alone cannot grant access")
        host.approve(canSend: false)
        try await wait("Approve read access") { phone.online && phone.activeID.map(host.online.contains) == true }
        guard let device = phone.activeID else { throw AppCheckFailure("Missing paired device") }
        return device
    }

    private static func checkRoster(_ host: RemoteHost, reader: RemoteClient, group: RemoteQuery,
                                    chat: RemoteQuery, send: RemoteQuery) async throws {
        // No catalog refresh on the reader. Rebuilding its workspace would mask a lost handle.
        func read(_ event: String) async throws {
            try expect(try await ask(reader, group) == .unchanged, "Keep the group readable after " + event)
            try expect(try await ask(reader, chat) == .unchanged, "Keep the project readable after " + event)
        }
        let other = RemoteClient(vault: Vault(), loopback: true)
        defer { other.pause() }
        let id = try await pair(other, to: host, name: "Second phone")
        try await read("a second phone joins")
        try expect(try await ask(other, group) == .error(.stale), "A second phone needs its own catalog")
        host.allow(id, canSend: true)
        try await wait("Grant access to the second phone") { host.peers.contains { $0.id == id && $0.canSend } }
        try await read("another phone gains write access")
        try expect(try await ask(reader, send) == .error(.readOnly), "A grant cannot spill over to the reader")
        host.allow(id, canSend: false)
        host.allow(id, canSend: true)
        host.allow(id, canSend: false)
        try expect(try await ask(other, send) == .error(.readOnly), "The latest restriction wins")
        try await read("another phone loses write access")
        host.revoke(id)
        try await wait("Remove only the second phone") { !other.online && host.online.count == 1 }
        try await read("another phone is revoked")
    }

    private static func checkDesignNotices(_ phone: RemoteClient, store: AppStore, suite: String,
                                           initial: RemoteDesign) async throws {
        // This peer is still read-only. Never start monitor() or refresh the
        // catalog after the first load. Changes must arrive as notices.
        let desk = PhoneWorkspace(archive: PhoneArchive(directory: RemoteStore.testDirectory))
        guard let defaults = UserDefaults(suiteName: suite) else { throw AppCheckFailure("Missing test preferences") }
        desk.bind(phone, active: true)
        await desk.reload()
        try expect(desk.design == initial && !desk.canEditDesign, "A reader follows the paired Mac")
        defaults.set(ScoreTheme.mystery.rawValue, forKey: ScoreTheme.preferenceKey)
        try await wait("Observe an AppStorage-only change") { desk.design?.theme == .mystery }
        defaults.set(ScoreTheme.music.rawValue, forKey: ScoreTheme.preferenceKey)
        try await wait("Subscribe again without polling or resending a task") { desk.design == initial }
        store.pageIvory = true
        try await wait("A reader receives a page color change independently") { desk.design?.ivory == true }
        store.pageIvory = false
        try await wait("Restoring the original page color is an explicit change") { desk.design == initial }
        store.colorGroupAvatars = true
        try await wait("A reader sees colorful avatars without changing the page or client icons") {
            desk.design?.coloredAvatars == true && desk.design?.colored == false && desk.design?.ivory == false
        }
        store.colorGroupAvatars = false
        try await wait("Restoring line art is independent of client icons") { desk.design == initial }
        try expect(phone.online && desk.libraryIssue == nil, "Notices leave the request stream intact")
        desk.bind(phone, active: false)
    }

    private static func checkDesign(_ phone: RemoteClient, store: AppStore, defaults: UserDefaults,
                                    initial: RemoteDesign, edited: RemoteDesign) async throws {
        func checkLibrary(_ expected: RemoteDesign) async throws {
            guard case .library(let listing) = try await ask(phone, .library), listing.canSend,
                  listing.design == expected, listing.colorAgentIcons == expected.colored,
                  listing.theme?.rawValue == expected.theme.rawValue else {
                throw AppCheckFailure("Refresh both the design and legacy icon preferences on the same connection")
            }
        }
        func savedAccents() -> [ProfileAccent] {
            ProfileAccent.Target.allCases.map { ProfileAccent.load(for: $0, from: defaults) }
        }
        let originalAccents = savedAccents()
        try expect(try await ask(phone, .updateDesign(from: initial, to: edited)) == .design(edited),
                   "A writable phone can change all design settings together")
        try await checkLibrary(edited)
        try expect(store.appearance == .dark && store.colorAgentIcons && store.activityChartStyle == .grid &&
                   store.pageIvory && defaults.bool(forKey: "pageIvory") &&
                   store.colorGroupAvatars && defaults.bool(forKey: "concertino.colorGroupAvatars") &&
                   defaults.string(forKey: "interfaceAppearance") == AppAppearance.dark.rawValue &&
                   defaults.string(forKey: ScoreTheme.preferenceKey) == ScoreTheme.mystery.rawValue &&
                   defaults.bool(forKey: WorkspaceSymbol.colorKey) &&
                   defaults.string(forKey: "activityChartStyle") == ActivityChartStyle.grid.rawValue &&
                   ProfileAccent.load(for: .combinedActivity, from: defaults).rgb == edited.combined &&
                   ProfileAccent.load(for: .codex, from: defaults).preset == .black &&
                   ProfileAccent.load(for: .antigravity, from: defaults).rgb == edited.antigravity,
                   "Persist the three separate accents, including black and white, and update live Mac controls")

        var legacy = edited
        legacy.ivory = nil
        legacy.coloredAvatars = nil
        var legacyEdit = legacy
        legacyEdit.colored = false
        var expected = edited
        expected.colored = false
        try expect(try await ask(phone, .updateDesign(from: legacy, to: legacyEdit)) == .design(expected),
                   "A seven-field phone can edit client icons without clearing ivory or avatar colors")
        try expect(try await ask(phone, .updateDesign(from: legacyEdit, to: legacy)) == .design(edited),
                   "Restoring icons from a legacy snapshot preserves the page color")
        var partial = legacyEdit
        partial.coloredAvatars = true
        try expect(try await ask(phone, .updateDesign(from: edited, to: partial)) == .error(.invalid),
                   "Dropping a supported setting in a proposal rejects the entire edit")
        partial.ivory = false
        partial.coloredAvatars = nil
        try expect(try await ask(phone, .updateDesign(from: legacy, to: partial)) == .error(.invalid),
                   "An edit cannot provide a new page color without a base value")
        try expect(try await ask(phone, .updateDesign(from: edited, to: partial)) == .error(.invalid),
                   "A client cannot remove avatar color support to change other settings")
        try await checkLibrary(edited)

        var lineArt = edited
        lineArt.coloredAvatars = false
        try expect(try await ask(phone, .updateDesign(from: edited, to: lineArt)) == .design(lineArt) &&
                   store.pageIvory && store.colorAgentIcons && !store.colorGroupAvatars,
                   "A phone can switch to line art while retaining ivory and colorful client icons")
        try expect(try await ask(phone, .updateDesign(from: lineArt, to: edited)) == .design(edited),
                   "A phone can restore just avatar colors")

        // The phone still holds the previous snapshot while the Mac changes two fields.
        store.appearance = .system
        var local = store.profileAccent(for: .agent(.antigravity))
        local.select(.pink)
        store.setProfileAccent(local, for: .agent(.antigravity))
        var latest = edited
        latest.appearance = .system
        latest.antigravity = local.rgb
        try await checkLibrary(latest)
        var proposal = edited
        proposal.combined = 0x197A6C
        latest.combined = proposal.combined
        let update = RemoteQuery.updateDesign(from: edited, to: proposal)
        try expect(try await ask(phone, update) == .design(latest), "Merge a different field without undoing Mac edits")
        try expect(try await ask(phone, update) == .design(latest), "Retry an identical edit without a conflict")

        var conflict = edited
        conflict.theme = .music
        conflict.ivory = false
        conflict.coloredAvatars = false
        conflict.antigravity = initial.antigravity
        try expect(try await ask(phone, .updateDesign(from: edited, to: conflict)) == .error(.stale),
                   "Conflicting changes to the same accent also reject theme and page color changes")
        var invalid = latest
        invalid.colored = false
        invalid.codex = -1
        try expect(try await ask(phone, .updateDesign(from: latest, to: invalid)) == .error(.invalid),
                   "Reject negative RGB values without applying other fields")
        invalid = latest
        invalid.combined = 0x1000000
        try expect(try await ask(phone, .updateDesign(from: invalid, to: latest)) == .error(.invalid),
                   "Validate the phone's base snapshot as well as its proposed colors")
        try await checkLibrary(latest)
        try expect(try await ask(phone, .updateDesign(from: latest, to: initial)) == .design(initial),
                   "Switch back to the Mac's original design")
        try await checkLibrary(initial)
        try expect(!store.pageIvory && defaults.object(forKey: "pageIvory") as? Bool == false,
                   "Persist an explicit return to the original page color")
        try expect(savedAccents() == originalAccents && defaults.double(forKey: "sessionListWidth") == 292,
                   "Switching presets preserves the remembered custom color and unrelated Mac preferences")
    }

    static func run() async throws {
        let suite = "RemoteControlChecks." + UUID().uuidString
        let root = URL(fileURLWithPath: "/" + suite + "/Studio", isDirectory: true)
        let source = Session(agent: .codex, uuid: UUID().uuidString.lowercased(), title: "Workshop",
                             roots: [root.path], updated: .now, archived: false, isChild: false, isSideChat: false,
                             projectID: nil, sourceFile: root.appendingPathComponent("never-opened.jsonl"),
                             codexDirectory: root.path, codexProjectID: "private-project")
        var delivered = [String](), suspended = true
        let shelf = GroupShelf(file: nil) { session, directory, prompt, _, _, _ in
            try expect(session.id == source.id && directory == root.path, "Route the exact reviewed member")
            delivered.append(prompt)
            try await wait("Release the synthetic answer after reconnect") { !suspended }
            return "校对完毕 🎻"
        }
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(AppAppearance.light.rawValue, forKey: "interfaceAppearance")
        defaults.set(ScoreTheme.music.rawValue, forKey: ScoreTheme.preferenceKey)
        defaults.set(true, forKey: WorkspaceSymbol.colorKey)
        do {
            let first = AppStore(defaults: defaults, localIndex: LocalIndex(home: root), fetchCodexQuota: { nil })
            try expect(first.colorAgentIcons && first.colorGroupAvatars, "Inherit the old shared color switch once")
            first.colorAgentIcons = false
        }
        defaults.set(ActivityChartStyle.score.rawValue, forKey: "activityChartStyle")
        defaults.set(292, forKey: "sessionListWidth")
        var combined = ProfileAccent(), codex = ProfileAccent(), antigravity = ProfileAccent()
        combined.setCustom(0x3962B6)
        combined.save(for: .combinedActivity, in: defaults)
        codex.setCustom(0x773344)
        codex.select(.purple)
        codex.save(for: .codex, in: defaults)
        antigravity.setCustom(0x086246)
        antigravity.save(for: .antigravity, in: defaults)
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: root),
                             groupShelf: shelf, fetchCodexQuota: { nil })
        try expect(!store.colorAgentIcons && store.colorGroupAvatars, "Relaunching does not inherit changed icon colors")
        store.colorGroupAvatars = false
        let desktop = Vault(), mobile = Vault()
        let host = RemoteHost(vault: desktop, loopback: true)
        let phone = RemoteClient(vault: mobile, loopback: true)
        let service = RemoteControl(file: nil, host: host)
        defer { suspended = false; phone.pause(); service.stop() }
        service.start(in: store)
        let device = try await pair(phone, to: host, name: "Test phone")
        try expect(try await ask(phone, .library) == .error(.busy), "Never read a half-loaded library")
        let bad = try await phone.request(Data(#"{"version":2,"body":{"library":{}}}"#.utf8))
        try expect(try RemoteWire.decode(RemoteReply.self, from: bad) == .error(.invalid), "Reject unknown wire versions")

        var library = Library()
        library.sessions = [source]
        library.projects = [Project(path: root.path, agents: [.codex], sessions: [source])]
        library.codexProjectIDs[root.path] = ["private-project"]
        store.loadTestLibrary(library)
        guard !store.canCollaborate, store.groups === shelf else { throw AppCheckFailure("Fixture must stay isolated") }
        var profile = GroupProfile(title: "Proofs", motif: 1)
        profile.set(GroupMember(session: source, directory: root.path, alias: "Editor", role: "校对",
                                motif: 1, participation: .named, joinedAfter: 0))
        await shelf.load()
        try await shelf.save(profile, revision: 0)
        let key = GroupDraftKey(group: profile.id, topic: nil)
        shelf.edit(.init(text: "Private Mac draft"), at: key)
        let bytes = try await phone.request(RemoteWire.encode(RemoteQuery.library))
        guard case .library(let listing) = try RemoteWire.decode(RemoteReply.self, from: bytes), !listing.canSend,
              let initial = listing.design,
              let room = listing.spaces.first(where: \.group)?.rooms.first?.id,
              let project = listing.spaces.first(where: { !$0.group }),
              let newChat = project.rooms.first(where: \.newChat),
              project.rooms.contains(where: { !$0.newChat && $0.title == source.title })
        else { throw AppCheckFailure("Missing read-only group or project listing") }
        let catalog = String(decoding: bytes, as: UTF8.self)
        try expect(![suite, source.uuid, "private-project", "Private Mac draft"].contains(where: catalog.contains),
                   "Do not disclose underlying paths, IDs or drafts")
        // Inspect the original frame. Decoding and re-encoding could discard private, unknown fields.
        let frame = try JSONSerialization.jsonObject(with: bytes) as? [String: Any]
        let body = frame?["body"] as? [String: [String: [String: Any]]]
        let fields = body?["library"]?["_0"]?["design"] as? NSDictionary
        let allowed: [String: Any] = ["appearance": "light", "theme": "music", "colored": false, "chart": "score",
                                      "combined": combined.rgb, "codex": codex.rgb, "antigravity": antigravity.rgb,
                                      "ivory": false, "coloredAvatars": false]
        try expect(fields?.isEqual(to: allowed) == true && initial.ivory == false && !store.pageIvory,
                   "Send only built-in choices and RGB, never private text or artwork")
        let edited = RemoteDesign(appearance: .dark, theme: .mystery, colored: true, chart: .grid,
                                  combined: 0xFFFFFF, codex: 0, antigravity: 0x24729C, ivory: true, coloredAvatars: true)
        let designEdit = RemoteQuery.updateDesign(from: initial, to: edited)
        try expect(try await ask(phone, designEdit) == .error(.readOnly) && store.remoteDesign == initial,
                   "A reader can see but cannot change the Mac design")
        try await checkDesignNotices(phone, store: store, suite: suite, initial: initial)
        guard case .page(let page) = try await ask(phone, .open(room: room, before: nil, known: nil)),
              page.members == ["Editor"], page.messages.isEmpty,
              case .page(let empty) = try await ask(phone, .open(room: newChat.id, before: nil, known: nil)),
              empty.messages.isEmpty else { throw AppCheckFailure("Read only the addressed room") }
        try expect(try await ask(phone, .open(room: room, before: nil, known: page.version)) == .unchanged,
                   "Reuse a known version until the room changes")
        try expect(try await ask(phone, .open(room: "g-invalid", before: nil, known: nil)) == .error(.notFound),
                   "A fabricated handle grants no access")

        let query = RemoteQuery.send(room: room, id: UUID(), text: "@Editor 请校对这一句")
        try expect(try await ask(phone, query) == .error(.readOnly), "Read access cannot request delivery")
        try await checkRoster(host, reader: phone, group: .open(room: room, before: nil, known: page.version),
                              chat: .open(room: newChat.id, before: nil, known: empty.version), send: query)
        func enable() async throws {
            host.allow(device, canSend: true)
            try await wait("Enable only after saving the grant") { host.peers.first?.canSend == true }
            guard case .library(let current) = try await ask(phone, .library), current.canSend else {
                throw AppCheckFailure("Changed grant missing on the active connection")
            }
        }
        try await enable()
        try await checkDesign(phone, store: store, defaults: defaults, initial: initial, edited: edited)
        let oversized = String(repeating: "🎻", count: RemoteWire.inputLimit / 4 + 1)
        try expect(try await ask(phone, .send(room: room, id: UUID(), text: oversized)) == .error(.tooLong),
                   "Apply the UTF-8 input limit even with permission")
        guard case .review(let old) = try await ask(phone, query) else { throw AppCheckFailure("Missing review") }
        let oldTicket = RemoteQuery.confirm(room: room, id: UUID(), ticket: old.ticket)
        host.allow(device, canSend: false)
        try expect(try await ask(phone, oldTicket) == .error(.readOnly), "Withdrawal takes effect immediately")
        try expect(try await ask(phone, designEdit) == .error(.readOnly) && store.remoteDesign == initial,
                   "A previously granted design edit cannot be replayed after withdrawal")
        try await enable()
        try expect(try await ask(phone, oldTicket) == .error(.stale), "Restoring access cannot revive a ticket")
        guard case .review(let review) = try await ask(phone, query), review.tasks.map(\.recipient) == ["Editor"],
              delivered.isEmpty else { throw AppCheckFailure("Preview must not submit any work") }
        let id = UUID()
        guard case .turn(let accepted) = try await ask(phone, .confirm(room: room, id: id, ticket: review.ticket)),
              accepted.id == id, accepted.state == .running else { throw AppCheckFailure("Missing acceptance receipt") }
        try await wait("Start the reviewed work before pausing") { !delivered.isEmpty }
        phone.pause()
        try await wait("Release the suspended connection") { host.online.isEmpty && !phone.online }
        phone.start()
        try await wait("Resume the saved connection without scanning") { phone.online && host.online == [device] }
        try expect(try await ask(phone, .status(id: id)) == .turn(accepted),
                   "The same pending turn survives a disconnect without starting a new request")
        guard case .page(let pending) = try await ask(phone, .open(room: room, before: nil, known: page.version)),
              pending.active, pending.messages.isEmpty else { throw AppCheckFailure("Hide unconfirmed exchanges") }
        suspended = false
        let deadline = ContinuousClock.now + .seconds(5)
        while case .turn(let turn) = try await ask(phone, .status(id: id)), turn.state == .running {
            guard ContinuousClock.now < deadline else { throw AppCheckFailure("Missing completed receipt") }
            try await Task.sleep(for: .milliseconds(15))
        }
        guard case .turn(let result) = try await ask(phone, .status(id: id)), result.id == id,
              result.state == .completed, result.reply == nil,
              case .page(let updated) = try await ask(phone, .open(room: room, before: nil, known: page.version)),
              updated.messages.last?.text == "校对完毕 🎻" else {
            throw AppCheckFailure("Return group answers only through the current membership-filtered page")
        }
        // Pausing access must disconnect an active client without revoking
        // the saved grant on either side. Only these in-memory vaults are used.
        let macPairings = desktop.load(), phonePairings = mobile.load()
        service.stop()
        try await wait("Stop the Mac listener and disconnect the phone") {
            host.online.isEmpty && !phone.online && host.invitation == nil
        }
        try expect((try? await ask(phone, .library)) == nil, "A paused host cannot serve a paired phone")
        phone.pause()
        try expect(!macPairings.isEmpty && !phonePairings.isEmpty &&
                   desktop.load() == macPairings && mobile.load() == phonePairings,
                   "Pausing remote access keeps both pairing records and their permissions intact")
        try await restore(store, desktop, mobile, device, room, page.version)
        try expect(delivered == review.tasks.map(\.task) && shelf.draft(key).text == "Private Mac draft",
                   "Only the reviewed prompt ran once and the Mac draft survived")
    }

    private static func restore(_ store: AppStore, _ desktop: Vault, _ mobile: Vault,
                                _ device: UUID, _ room: String, _ previous: String) async throws {
        let host = RemoteHost(vault: desktop, loopback: true)
        let phone = RemoteClient(vault: mobile, loopback: true)
        let service = RemoteControl(file: nil, host: host)
        defer { phone.pause(); service.stop() }
        service.start(in: store)
        phone.start()
        try await wait("Reconnect both endpoints at startup") { phone.online && host.online == [device] }
        guard case .library(let listing) = try await ask(phone, .library), listing.canSend,
              case .page(let page) = try await ask(phone, .open(room: room, before: nil, known: previous)),
              page.messages.count == 2, page.messages.last?.text == "校对完毕 🎻"
        else { throw AppCheckFailure("Restore the saved grant and load only confirmed messages") }
        host.revoke(device)
        try await wait("Revoke the connected phone") {
            host.online.isEmpty && !phone.online && host.peers.isEmpty && desktop.load().isEmpty
        }
        try expect((try? await ask(phone, .library)) == nil, "A revoked phone cannot read the library")
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class RemoteControlTests: XCTestCase {
    @MainActor func testRemoteControl() async throws { try await RemoteControlChecks.run() }
}
#endif
#endif

#if os(iOS) || DEBUG || CONCERTINO_PORTABLE_TEST
import Combine
import Foundation

@MainActor protocol PhoneConnection: AnyObject {
    var peers: [RemotePeer] { get }
    var activeID: UUID? { get }
    var online: Bool { get }
    func forget(_ id: UUID)
    func request(_ payload: Data) async throws -> Data
}

extension RemoteClient: PhoneConnection {}

struct RoomKey: Codable, Hashable, Sendable {
    let peer: UUID
    let room: String
}

struct Unfinished: Codable, Equatable, Sendable {
    let id: UUID
    let submitted: String?
    let revision: UUID?
    let newChat: Bool
    let confirming: Bool
    var stopRequested = false
}

struct LocalNote: Codable, Equatable {
    var draft = ""
    var revision: UUID?
    var pending: Unfinished?
    var touched: Date?

    // Keep the submitted draft on disk for recovery. A new edit, even with the
    // same text, belongs to the next turn and must stay in the composer.
    var editableText: String {
        guard let pending, pending.revision == revision, pending.submitted == draft else { return draft }
        return ""
    }
}

extension RemoteProblem {
    var requiresCheck: Bool { self == .unknown || self == .interrupted }
}

struct InboxEntry: Identifiable {
    let room: RemoteRoom
    let space: String
    let spaceID: String
    let note: LocalNote?
    let check: Bool
    let canReview: Bool

    var id: String { room.id }
    var working: Bool { !check && (note?.pending != nil || room.active == true) }
    var review: Bool { canReview && !working && !check && room.needsReview == true }
    var needsAttention: Bool { check || review }
    var draft: Bool { note?.editableText.isEmpty == false }
    var date: Date? {
        guard let touched = note?.touched else { return room.updated }
        return max(touched, room.updated ?? touched)
    }

    static func ordered(_ library: RemoteLibrary, peer: UUID, notes: [RoomKey: LocalNote],
                        problems: [RoomKey: RemoteProblem]) -> [InboxEntry] {
        var entries: [InboxEntry] = []
        for area in library.spaces {
            for room in area.rooms {
                let key = RoomKey(peer: peer, room: room.id)
                let note = notes[key]
                if room.newChat && note?.pending == nil && note?.draft.isEmpty != false { continue }
                entries.append(InboxEntry(room: room, space: area.title, spaceID: area.id, note: note,
                                          check: note?.pending != nil && problems[key]?.requiresCheck == true,
                                          canReview: library.canSend && room.writable && room.kind == .group))
            }
        }
        return entries.sorted { lhs, rhs in
            if lhs.needsAttention != rhs.needsAttention { return lhs.needsAttention }
            return (lhs.date ?? .distantPast) > (rhs.date ?? .distantPast)
        }
    }
}

struct Approval: Identifiable {
    let key: RoomKey
    let review: RemoteReview
    let revision: UUID?
    let expires = ContinuousClock.now.advanced(by: .seconds(600))
    var id: UUID { review.ticket }
}

struct PhoneArchive {
    let directory: URL

    init(directory: URL = URL.applicationSupportDirectory) {
        self.directory = directory.appending(path: "Companion", directoryHint: .isDirectory)
    }

    private var file: URL { directory.appending(path: "Drafts.json") }

    func read() throws -> [RoomKey: LocalNote] {
        do {
            return try JSONDecoder().decode([RoomKey: LocalNote].self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile { return [:] }
    }

    func write(_ notes: [RoomKey: LocalNote]) throws {
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.complete])
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        try JSONEncoder().encode(notes).write(to: file, options: [.atomic, .completeFileProtection])
    }

    func remove() throws {
        do { try FileManager.default.removeItem(at: file) }
        catch CocoaError.fileNoSuchFile { return }
    }
}

@MainActor final class PhoneWorkspace: ObservableObject {
    @Published private(set) var peer: UUID?
    @Published private(set) var library: RemoteLibrary? { didSet { updateSpaceTitle() } }
    @Published private(set) var room: RemoteRoom? { didSet { updateSpaceTitle() } }
    @Published private(set) var page: RemotePage?
    @Published private(set) var notes: [RoomKey: LocalNote] = [:]
    @Published private(set) var turns: [RoomKey: RemoteTurn] = [:]
    @Published private(set) var problems: [RoomKey: RemoteProblem] = [:]
    @Published private(set) var libraryIssue: RemoteProblem?
    @Published private(set) var designIssue: RemoteProblem?
    @Published private(set) var motifIssue: RemoteProblem?
    @Published private var motifWrite: UUID?
    @Published private var pendingDesign: RemoteDesign?
    @Published private(set) var storageIssue = false
    @Published private(set) var loadingEarlier = false
    @Published private(set) var stopping: [UUID: UUID] = [:]
    @Published private var reviewToken: UUID?
    @Published private var pageCurrent = false
    @Published var approval: Approval?

    private let archive: PhoneArchive
    private var loaded = false
    private var writing: Task<Void, Never>?
    private var previous: Task<Void, Never>?
    private weak var client: (any PhoneConnection)?
    private var connected = false
    private var epoch = UUID()
    private var reading: UUID?
    private var listing: UUID?
    private var designWrite: UUID?
    private var submitting = Set<UUID>()
    private var checking = Set<UUID>()
    private var failedReads = Set<RoomKey>()
    private var lastSync: ContinuousClock.Instant?
    private var directoryChanged = false
    private var resume: RoomKey?
    private var issued: RoomKey?
    private var creatingHere: UUID?
    private var forgotten = Set<UUID>()

    init(archive: PhoneArchive = PhoneArchive()) { self.archive = archive }

    var current: RoomKey? {
        guard let peer, let room else { return nil }
        return RoomKey(peer: peer, room: room.id)
    }
    var reviewing: Bool { reviewToken != nil }
    var canEditDraft: Bool { loaded }
    private(set) var spaceTitle: String?

    private func updateSpaceTitle() {
        guard let room else { spaceTitle = nil; return }
        spaceTitle = library?.spaces.first { $0.rooms.contains(where: { $0.id == room.id }) }?.title
    }

    func bind(_ client: any PhoneConnection, active: Bool) {
        self.client = client
        let next = active ? client.activeID : peer
        let online = active && client.online && client.peers.contains { $0.id == next && !forgotten.contains($0.id) }
        if online && (!loaded || storageIssue || peer != next || !connected) { restoreDrafts() }
        if peer != next || online != connected {
            epoch = UUID()
            clearRemote(keepRoom: peer == next)
            if peer != next { peer = next }
            connected = online
        }
        if !active && loaded && (writing != nil || storageIssue) { save() }
    }

    func restoreDrafts() {
        guard let client, !client.peers.isEmpty else { return }
        do {
            let restored = loaded ? notes : try archive.read()
            let paired = Set(client.peers.map(\.id)).subtracting(forgotten)
            let kept = restored.filter {
                paired.contains($0.key.peer) && (!$0.value.draft.isEmpty || $0.value.pending != nil)
            }
            if !loaded || kept != notes { notes = kept }
            loaded = true
            if kept.count < restored.count || storageIssue { save() }
        } catch { storageIssue = true }
    }

    private func clearRemote(keepRoom: Bool, issue: RemoteProblem? = nil) {
        if writing != nil { save() }
        resume = keepRoom ? current ?? resume : nil
        issued = nil
        creatingHere = nil
        listing = nil
        clearDesign()
        clearPage()
        lastSync = nil
        directoryChanged = false
        if room != nil { room = nil }
        if library != nil { library = nil }
        if !turns.isEmpty { turns = [:] }
        if !problems.isEmpty { problems = [:] }
        failedReads = []
        if !stopping.isEmpty { stopping = [:] }
        if libraryIssue != issue { libraryIssue = issue }
    }

    private func clearPage() {
        reading = nil
        if motifWrite != nil { motifWrite = nil }
        if motifIssue != nil { motifIssue = nil }
        if page != nil { page = nil }
        if pageCurrent { pageCurrent = false }
        if loadingEarlier { loadingEarlier = false }
        if reviewToken != nil { reviewToken = nil }
        if approval != nil { approval = nil }
    }

    @discardableResult func save() -> Bool {
        writing?.cancel()
        writing = nil
        guard loaded else { return false }
        do {
            try archive.write(notes)
            if storageIssue { storageIssue = false }
            return true
        } catch {
            if !storageIssue { storageIssue = true }
            return false
        }
    }

    func forget(_ id: UUID) {
        forgotten.insert(id)
        notes = notes.filter { !forgotten.contains($0.key.peer) }
        if id == peer {
            epoch = UUID()
            connected = false
            clearRemote(keepRoom: false)
            peer = nil
        }
        if client?.peers.map(\.id) == [id] {
            do { try archive.remove(); storageIssue = false }
            catch { storageIssue = true }
        } else if loaded { save() }
        else { restoreDrafts() }
        client?.forget(id)
    }

    func edit(_ text: String, in key: RoomKey) {
        guard current == key, live(epoch), loaded, text != (notes[key]?.editableText ?? "") else { return }
        let pending = notes[key]?.pending
        notes[key] = text.isEmpty && pending == nil ? nil :
            LocalNote(draft: text, revision: UUID(), pending: pending, touched: .now)
        if pending == nil {
            if let issue = problems[key], !failedReads.contains(key), ![.readOnly, .locked, .notFound].contains(issue) {
                problems[key] = nil
            }
            if turns[key] != nil { turns[key] = nil }
            if approval?.revision != nil { approval = nil }
        }
        writing?.cancel()
        writing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { self?.save() }
        }
    }

    private func removeEmpty(_ key: RoomKey) {
        if notes[key]?.draft.isEmpty == true && notes[key]?.pending == nil { notes[key] = nil }
    }

    func select(_ target: RemoteRoom?, on id: UUID) {
        guard peer == id, live(epoch), library != nil else { return }
        guard target?.id != room?.id else { return }
        guard let target else { show(nil); return }
        guard let live = library?.spaces.lazy.flatMap(\.rooms).first(where: { $0.id == target.id }) else { return }
        show(live)
    }

    func show(_ target: RemoteRoom?) {
        if writing != nil { save() }
        if let key = current, notes[key]?.pending == nil, turns[key] != nil { turns[key] = nil }
        resume = nil
        issued = nil
        creatingHere = nil
        clearPage()
        if room != target { room = target }
    }

    private func live(_ session: UUID) -> Bool {
        guard epoch == session, connected, let peer, let client else { return false }
        return client.activeID == peer && client.online && client.peers.contains { $0.id == peer }
    }

    private func request(_ query: RemoteQuery, _ session: UUID, token: UUID? = nil) async throws -> RemoteReply {
        guard live(session), let client else { throw RemoteProblem.offline }
        let last = previous
        let task = Task { @MainActor () throws -> RemoteReply in
            await last?.value
            guard self.live(session) else { throw RemoteProblem.offline }
            switch query {
            case .status: break
            case .library:
                guard let token, self.listing == token else { throw RemoteProblem.stale }
            case .watchDesign:
                guard self.library?.design != nil else { throw RemoteProblem.stale }
            case .updateDesign:
                guard let token, self.designWrite == token, self.canEditDesign else { return .error(.readOnly) }
            case .setMotif(let target, let member, let from, _):
                guard let token, self.motifWrite == token, self.motifsAvailable else { return .error(.readOnly) }
                guard self.current?.room == target, self.selectedMotif(member) == from else { return .error(.stale) }
            case .open: guard self.library != nil else { throw RemoteProblem.locked }
            case .send(let target, _, _), .confirm(let target, _, _), .review(let target, _), .stop(let target, _):
                guard let library = self.library, library.canSend else { return .error(.readOnly) }
                if let destination = library.spaces.lazy.flatMap(\.rooms).first(where: { $0.id == target }) {
                    guard destination.writable else { return .error(.readOnly) }
                } else if self.issued?.room != target || !self.pageCurrent { return .error(.notFound) }
            }
            let data = try await client.request(RemoteWire.encode(query))
            guard self.live(session) else { throw RemoteProblem.offline }
            let reply = try RemoteWire.decode(RemoteReply.self, from: data)
            // Publish in wire order, before a queued request can observe older permissions or preferences.
            switch (query, reply) {
            case (_, .error(.locked)): self.clearRemote(keepRoom: true, issue: .locked)
            case (.library, .library(let value)) where self.listing == token:
                if self.library != value { self.library = value }
                if !value.canSend || value.design == nil { self.clearDesign() }
                self.followDesign(session)
            case (.watchDesign, .design(let value)) where self.library?.design != nil:
                if self.library?.design != value { self.library?.design = value }
            case (.updateDesign, .design(let saved)) where self.designWrite == token:
                if self.library?.design != saved { self.library?.design = saved }
            default: break
            }
            return reply
        }
        previous = Task { _ = await task.result }
        return try await task.value
    }

    var design: RemoteDesign? { pendingDesign ?? library?.design }

    // Re-arm after a single notice. Fetching the current design at registration
    // also covers edits between the library snapshot and the first subscription.
    private func followDesign(_ session: UUID) {
        guard live(session), library?.design != nil,
              let events = client as? any RemoteDesignNotifications, events.onDesignChange == nil else { return }
        events.onDesignChange = { [weak self] in self?.followDesign(session) }
        Task { [weak self, weak events] in
            guard let self, self.live(session) else { return }
            if case .design = try? await self.request(.watchDesign, session) { return }
            if self.live(session) { events?.onDesignChange = nil }
        }
    }

    var canEditDesign: Bool {
        live(epoch) && libraryIssue == nil && library?.canSend == true && library?.design != nil
    }

    private func clearDesign(_ issue: RemoteProblem? = nil) {
        designWrite = nil
        if pendingDesign != nil { pendingDesign = nil }
        if designIssue != issue { designIssue = issue }
    }

    func changeDesign(_ next: RemoteDesign) {
        guard canEditDesign, let original = library?.design, next != design,
              (original.ivory == nil) == (next.ivory == nil),
              (original.coloredAvatars == nil) == (next.coloredAvatars == nil) else { return }
        if designIssue != nil { designIssue = nil }
        pendingDesign = next
        guard designWrite == nil else { return }
        let token = UUID(), session = epoch
        designWrite = token
        Task {
            var base = original
            do {
                while designWrite == token, let target = pendingDesign {
                    try await Task.sleep(for: .milliseconds(140))
                    guard live(session), designWrite == token else { return }
                    guard canEditDesign else { throw libraryIssue ?? RemoteProblem.readOnly }
                    if target != pendingDesign { continue }
                    if target == base { break }
                    let reply = try await request(.updateDesign(from: base, to: target), session, token: token)
                    guard live(session), designWrite == token, let latest = pendingDesign else { return }
                    if case .error(let issue) = reply { throw issue }
                    guard case .design = reply, let current = library?.design else { throw RemoteProblem.invalid }
                    if latest == target { break }
                    // Replay only edits made while this write was in flight, never an old snapshot.
                    base = current
                    pendingDesign = try current.merging(latest, from: target)
                }
                if designWrite == token { clearDesign() }
            } catch {
                guard live(session), designWrite == token else { return }
                let issue = error as? RemoteProblem ?? .offline
                clearDesign(issue)
                if issue == .stale || issue == .readOnly { await reload() }
            }
        }
    }

    private var motifsAvailable: Bool {
        live(epoch) && lastSync != nil && libraryIssue == nil && library?.canSend == true &&
            room?.kind == .group && pageCurrent && page?.groupMotif != nil && spaceTitle != nil
    }

    var canEditMotifs: Bool { motifsAvailable && motifWrite == nil }

    private func selectedMotif(_ member: String?) -> Int? {
        guard let member else { return page?.groupMotif }
        return page?.participants?.first { $0.avatarKey == member }?.motif
    }

    func motif(for key: String?, fallback: Int?) -> Int? {
        guard let key else { return fallback }
        return selectedMotif(key) ?? fallback
    }

    func changeMotif(member: String?, from: Int, to: Int, in key: RoomKey) async {
        guard key == current, canEditMotifs, (0..<12).contains(from), (0..<12).contains(to) else { return }
        guard from == selectedMotif(member) else { motifIssue = .stale; return }
        motifIssue = nil
        guard from != to else { return }
        let session = epoch, token = UUID()
        motifWrite = token
        defer { if motifWrite == token { motifWrite = nil } }
        do {
            let reply = try await request(.setMotif(room: key.room, member: member, from: from, to: to),
                                          session, token: token)
            guard live(session), current == key, motifWrite == token else { return }
            if case .error(let error) = reply { throw error }
            guard case .page(let updated) = reply, updated.groupMotif != nil else { throw RemoteProblem.invalid }
            replaceGroupPage(updated)
        } catch {
            guard live(session), current == key, motifWrite == token else { return }
            let problem = error as? RemoteProblem ?? .offline
            motifIssue = problem
            if problem == .readOnly || problem == .notFound { lastSync = nil }
            // Refresh a conflicting choice without retrying the write.
            if problem == .stale { await read() }
        }
    }

    func monitor() async {
        let session = epoch
        var delayed: [UUID: ContinuousClock.Instant] = [:]
        while live(session) && !Task.isCancelled {
            let pending = notes.compactMap { key, value in key.peer == peer && value.pending != nil ? key : nil }
            var working = false
            delayed = delayed.filter { $0.value > .now }
            for key in pending {
                guard live(session), !Task.isCancelled else { return }
                guard let id = notes[key]?.pending?.id, delayed[id] == nil || problems[key]?.requiresCheck != true else { continue }
                await check(key, refresh: false)
                if problems[key]?.requiresCheck == true {
                    delayed[id] = .now.advanced(by: .seconds(30))
                } else if notes[key]?.pending != nil { working = true }
            }
            guard live(session), !Task.isCancelled else { return }
            if (directoryChanged && current == nil) || lastSync.map({ $0.duration(to: .now) >= .seconds(15) }) ?? true {
                await reload()
            }
            guard live(session), !Task.isCancelled else { return }
            if current != nil { await read() }
            try? await Task.sleep(for: .seconds(working || page?.active == true ? 2 : 5))
        }
    }

    func reload() async {
        let session = epoch
        guard live(session), listing == nil else { return }
        let token = UUID()
        listing = token
        defer { if listing == token { listing = nil } }
        do {
            let reply = try await request(.library, session, token: token)
            guard live(session), listing == token else { return }
            if case .error(let issue) = reply { throw issue }
            guard case .library(let value) = reply else { throw RemoteProblem.invalid }
            lastSync = .now
            directoryChanged = false
            if libraryIssue != nil { libraryIssue = nil }
            if let resume, resume.peer == peer {
                show(value.spaces.lazy.flatMap(\.rooms).first { $0.id == resume.room })
            }
            if let room, let key = current {
                if let updated = value.spaces.lazy.flatMap(\.rooms).first(where: { $0.id == room.id }) {
                    issued = nil
                    if room != updated { self.room = updated }
                    if !updated.writable && approval != nil { approval = nil }
                    if updated.writable && value.canSend && problems[key] == .readOnly { problems[key] = nil }
                    if updated.newChat && problems[key] == .notFound { problems[key] = nil }
                } else if issued != key {
                    clearPage()
                    if room.preview != nil || room.needsReview != nil {
                        var hidden = room
                        hidden.preview = nil
                        hidden.needsReview = nil
                        self.room = hidden
                    }
                    if problems[key]?.requiresCheck != true, problems[key] != .notFound {
                        problems[key] = .notFound
                        failedReads.insert(key)
                    }
                }
            }
            if !value.canSend {
                if approval != nil { approval = nil }
                if reviewToken != nil { reviewToken = nil }
            }
        } catch {
            guard live(session), listing == token else { return }
            let issue = error as? RemoteProblem ?? .offline
            if libraryIssue != issue { libraryIssue = issue }
        }
    }

    func read(earlier: Bool = false) async {
        let session = epoch
        guard let key = current, room?.newChat == false, live(session), lastSync != nil, spaceTitle != nil || issued == key,
              reading == nil, !earlier || pageCurrent else { return }
        let before = earlier ? page?.older : nil
        if earlier && before == nil { return }
        let token = UUID()
        reading = token
        if earlier { loadingEarlier = true }
        defer {
            if reading == token {
                reading = nil
                if earlier { loadingEarlier = false }
            }
        }
        do {
            let query = RemoteQuery.open(room: key.room, before: before, known: earlier ? nil : page?.version)
            let reply = try await request(query, session)
            guard live(session), current == key, reading == token else { return }
            if case .error(let issue) = reply { throw issue }
            if case .page(let incoming) = reply {
                if room?.kind == .group {
                    // An unchanged latest page also verifies this device's roster revision.
                    // Aliases alone do not establish that an old page is still visible.
                    if earlier, let old = page {
                        let proof = try await request(.open(room: key.room, before: nil, known: old.version), session)
                        guard live(session), current == key, reading == token else { return }
                        if case .error(let issue) = proof { throw issue }
                        if case .page(let latest) = proof { replaceGroupPage(latest) }
                        else if proof == .unchanged, old.members == incoming.members, old.participants == incoming.participants {
                            page = Self.merge(old, incoming, before: before)
                        } else { throw RemoteProblem.stale }
                    } else { replaceGroupPage(incoming) }
                } else {
                    if !earlier {
                        if page != nil || incoming.messages.last?.fromMe != false { invalidatePreviews() }
                        if room?.preview == nil && incoming.messages.last?.fromMe == false { directoryChanged = true }
                        if turns[key]?.reply != nil && !incoming.messages.isEmpty { turns[key] = nil }
                    }
                    page = Self.merge(page, incoming, before: before)
                }
            } else if reply != .unchanged || page == nil || earlier { throw RemoteProblem.invalid }
            if !pageCurrent { pageCurrent = true }
            if failedReads.remove(key) != nil,
               problems[key]?.requiresCheck != true || notes[key]?.pending == nil { problems[key] = nil }
        } catch {
            guard live(session), current == key, reading == token else { return }
            let problem = error as? RemoteProblem ?? .offline
            if pageCurrent { pageCurrent = false }
            if room?.kind == .group || problem == .locked || problem == .notFound || problem == .stale {
                invalidatePreviews()
                clearPage()
            }
            if problem == .locked || problem == .stale || problem == .notFound { lastSync = nil }
            if problems[key]?.requiresCheck != true || notes[key]?.pending == nil {
                failedReads.insert(key)
                if problems[key] != problem { problems[key] = problem }
            }
        }
    }

    private func replaceGroupPage(_ latest: RemotePage) {
        if let icon = latest.groupMotif, room?.motif != icon { updateGroupIcon(icon) }
        if let old = page, let content = old.contentVersion, content == latest.contentVersion {
            // A visual change does not shorten paged history or discard a pending approval.
            page = RemotePage(version: latest.version, messages: old.messages, older: old.older,
                              members: latest.members, active: latest.active, participants: latest.participants,
                              groupMotif: latest.groupMotif, contentVersion: content)
            return
        }
        if page?.version != latest.version || page?.participants != latest.participants {
            if page != nil || (latest.messages.isEmpty && room?.preview != nil) || room?.updated != latest.messages.last?.date {
                invalidatePreviews()
            }
            if approval != nil { approval = nil }
            if reviewToken != nil { reviewToken = nil }
        }
        page = latest
    }

    private func updateGroupIcon(_ icon: Int) {
        guard let id = room?.id, let library,
              let index = library.spaces.firstIndex(where: { $0.group && $0.rooms.contains { $0.id == id } }) else { return }
        let space = library.spaces[index]
        var rows = space.rooms
        for i in rows.indices { rows[i].motif = icon }
        var spaces = library.spaces
        spaces[index] = .init(id: space.id, title: space.title, group: true, rooms: rows)
        self.library = RemoteLibrary(canSend: library.canSend, spaces: spaces, theme: library.theme,
                                     colorAgentIcons: library.colorAgentIcons, design: library.design)
        room?.motif = icon
    }

    private func invalidatePreviews() {
        guard let room, let library,
              let index = library.spaces.firstIndex(where: { $0.rooms.contains { $0.id == room.id } }) else { return }
        let space = library.spaces[index]
        var rows = space.rooms
        if page != nil { directoryChanged = true }
        var changed = false
        for i in rows.indices where space.group || rows[i].id == room.id {
            guard rows[i].preview != nil || rows[i].needsReview != nil else { continue }
            rows[i].preview = nil
            rows[i].needsReview = nil
            changed = true
        }
        guard changed else { return }
        directoryChanged = true
        var spaces = library.spaces
        spaces[index] = .init(id: space.id, title: space.title, group: space.group, rooms: rows)
        self.library = RemoteLibrary(canSend: library.canSend, spaces: spaces, theme: library.theme,
                                     colorAgentIcons: library.colorAgentIcons, design: library.design)
        if let row = rows.first(where: { $0.id == room.id }), row != room { self.room = row }
    }

    static func merge(_ old: RemotePage?, _ fresh: RemotePage, before: String?) -> RemotePage {
        guard let old, old.members == fresh.members, old.participants == fresh.participants else { return fresh }
        if let before {
            let ids = Set(old.messages.map(\.id))
            return RemotePage(version: old.version, messages: fresh.messages.filter { !ids.contains($0.id) } + old.messages,
                              older: fresh.older == before ? nil : fresh.older, members: old.members, active: old.active,
                              participants: old.participants, groupMotif: old.groupMotif, contentVersion: old.contentVersion)
        }
        guard fresh.older != nil, let first = fresh.messages.first,
              let index = old.messages.firstIndex(where: { $0.id == first.id }), index > 0 else { return fresh }
        return RemotePage(version: fresh.version, messages: Array(old.messages[..<index]) + fresh.messages,
                          older: old.older, members: fresh.members, active: fresh.active, participants: fresh.participants,
                          groupMotif: fresh.groupMotif, contentVersion: fresh.contentVersion)
    }

    func writable(_ key: RoomKey) -> Bool {
        current == key && live(epoch) && lastSync != nil && libraryIssue == nil &&
            library?.canSend == true && room?.writable == true &&
            ((page != nil && pageCurrent) || (room?.newChat == true && spaceTitle != nil)) &&
            page?.active != true && loaded && !storageIssue &&
            notes[key]?.pending == nil && !reviewing && problems[key] != .locked && problems[key] != .notFound
    }

    func send(_ key: RoomKey) {
        guard writable(key), approval == nil, let text = notes[key]?.draft,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= RemoteWire.inputLimit, !text.utf8.contains(0) else { return }
        let id = UUID()
        let query = RemoteQuery.send(room: key.room, id: id, text: text)
        if room?.kind == .group {
            guard var note = notes[key] else { return }
            if note.revision == nil { note.revision = UUID() }
            note.touched = .now
            notes[key] = note
            guard save() else { return }
            preview(query, in: key, revision: note.revision)
            return
        }
        submit(query, in: key,
               pending: Unfinished(id: id, submitted: text, revision: notes[key]?.revision,
                                   newChat: room?.newChat == true, confirming: false))
    }

    func review(_ line: RemotePage.Line, in key: RoomKey) {
        guard writable(key), room?.kind == .group, approval == nil, line.proposal,
              page?.messages.contains(line) == true else { return }
        preview(.review(room: key.room, proposal: line.id), in: key, revision: nil)
    }

    private func preview(_ query: RemoteQuery, in key: RoomKey, revision: UUID?) {
        let session = epoch, token = UUID()
        reviewToken = token
        problems[key] = nil
        turns[key] = nil
        Task {
            do {
                let reply = try await request(query, session)
                guard live(session), current == key, reviewToken == token else { return }
                if case .error(let issue) = reply { throw issue }
                guard case .review(let preview) = reply, !preview.tasks.isEmpty else { throw RemoteProblem.invalid }
                guard revision == nil || revision == notes[key]?.revision else { throw RemoteProblem.stale }
                reviewToken = nil
                if writable(key) { approval = Approval(key: key, review: preview, revision: revision) }
            } catch {
                guard live(session), current == key, reviewToken == token else { return }
                reviewToken = nil
                let issue = error as? RemoteProblem ?? .offline
                problems[key] = issue.requiresCheck ? .offline : issue
                if issue == .readOnly { lastSync = nil; await reload() }
            }
        }
    }

    func confirm(_ item: Approval) {
        guard approval?.id == item.id, writable(item.key),
              item.revision == nil || notes[item.key]?.revision == item.revision else { return }
        approval = nil
        guard item.expires > .now else { problems[item.key] = .stale; return }
        let id = UUID()
        submit(.confirm(room: item.key.room, id: id, ticket: item.id), in: item.key,
               pending: Unfinished(id: id, submitted: item.revision == nil ? nil : notes[item.key]?.draft,
                                   revision: item.revision, newChat: false, confirming: true))
    }

    private func submit(_ query: RemoteQuery, in key: RoomKey, pending: Unfinished) {
        let session = epoch
        let original = notes[key]
        var next = original ?? LocalNote()
        next.pending = pending
        next.touched = .now
        notes[key] = next
        guard save() else {
            notes[key] = original
            return
        }
        if pending.newChat { creatingHere = pending.id }
        if problems[key] != nil { problems[key] = nil }
        if turns[key] != nil { turns[key] = nil }
        submitting.insert(pending.id)
        Task {
            defer { submitting.remove(pending.id) }
            await observe(query, key: key, pending: pending, session: session, initial: true)
        }
    }

    func check(_ key: RoomKey, refresh: Bool = true) async {
        guard key.peer == peer, let pending = notes[key]?.pending, live(epoch),
              !submitting.contains(pending.id), checking.insert(pending.id).inserted else { return }
        defer { checking.remove(pending.id) }
        await observe(.status(id: pending.id), key: key, pending: pending, session: epoch, refresh: refresh)
    }

    func stop(_ key: RoomKey) {
        guard current == key, live(epoch), room?.kind == .group, library?.canSend == true, room?.writable == true,
              let turn = turns[key], turn.state == .running, turn.canStop,
              let pending = notes[key]?.pending, pending.id == turn.id, !pending.stopRequested,
              stopping[turn.id] == nil else { return }
        let session = epoch
        stopping[turn.id] = session
        Task {
            defer { if stopping[turn.id] == session { stopping[turn.id] = nil } }
            await observe(.stop(room: turn.room, id: turn.id), key: key, pending: pending, session: session)
        }
    }

    private func observe(_ query: RemoteQuery, key: RoomKey, pending: Unfinished,
                         session: UUID, initial: Bool = false, refresh: Bool = true) async {
        let reply: RemoteReply
        do { reply = try await request(query, session) }
        catch { reply = .error(.unknown) }
        guard live(session), key.peer == peer, notes[key]?.pending?.id == pending.id else { return }
        if reply == .error(.locked) { return }
        if case .stop = query, case .error(let issue) = reply {
            if issue == .readOnly { lastSync = nil; await reload() }
            await check(key)
            return
        }
        var refreshRoom: String?
        switch reply {
        case .turn(let result) where result.id == pending.id && (pending.newChat || result.room == key.room):
            if case .stop = query, result.state == .running, result.problem == nil {
                notes[key]?.pending?.stopRequested = true
                save()
            }
            let issue: RemoteProblem? = result.state == .interrupted ? .interrupted : result.problem
            let showReply = !pending.confirming && current == key && page?.messages.isEmpty == true
            let turn = RemoteTurn(id: result.id, room: result.room, state: result.state,
                                  reply: showReply ? result.reply : nil,
                                  problem: issue, canStop: result.canStop)
            if turn == turns[key] && problems[key] == issue { return }
            refreshRoom = turn.room
            if problems[key] != issue { problems[key] = issue }
            turns[key] = turn
            if let text = pending.submitted, notes[key]?.revision == pending.revision {
                if issue?.requiresCheck != true && (turn.state == .running || turn.state == .completed) {
                    if notes[key]?.draft == text { notes[key]?.draft = "" }
                } else if notes[key]?.draft.isEmpty == true {
                    notes[key]?.draft = text
                }
            }
            if turn.state == .running || issue?.requiresCheck == true { break }
            notes[key]?.pending = nil
            if pending.newChat || issue == .readOnly || issue == .notFound || issue == .stale { lastSync = nil }
            if turn.state == .completed { directoryChanged = true }
            if pending.newChat && turn.state == .completed && turn.room != key.room && !turn.room.isEmpty {
                let destination = RoomKey(peer: key.peer, room: turn.room)
                if current == key, creatingHere == pending.id, notes[destination] == nil,
                   let followUp = notes[key], !followUp.draft.isEmpty, followUp.revision != pending.revision {
                    notes[destination] = followUp
                    notes[key] = nil
                }
                if notes[destination]?.pending == nil { turns[destination] = turn }
                turns[key] = nil
                let canFollow = notes[key]?.draft.isEmpty != false
                if canFollow && resume == key { resume = destination }
                if canFollow, current == key, let old = room {
                    show(RemoteRoom(id: turn.room, title: old.title, kind: old.kind, updated: nil,
                                    writable: old.writable, newChat: false))
                    issued = destination
                }
            }
        case .error(let issue) where initial && !issue.requiresCheck:
            notes[key]?.pending = nil
            problems[key] = issue
            if issue == .readOnly { lastSync = nil }
        default:
            // A lost response says nothing about delivery. Keep the original ID.
            let issue: RemoteProblem = reply == .error(.interrupted) ? .interrupted : .unknown
            if problems[key] == issue { return }
            problems[key] = issue
            if let text = pending.submitted, notes[key]?.revision == pending.revision,
               notes[key]?.draft.isEmpty == true { notes[key]?.draft = text }
        }
        if creatingHere == pending.id && notes[key]?.pending == nil { creatingHere = nil }
        removeEmpty(key)
        save()
        guard refresh else { return }
        if lastSync == nil && live(session) { await reload() }
        if live(session), let refreshRoom, current?.room == refreshRoom { await read() }
    }

    func acknowledge(_ key: RoomKey, id: UUID) {
        guard current == key, problems[key]?.requiresCheck == true, notes[key]?.pending?.id == id else { return }
        if creatingHere == id { creatingHere = nil }
        notes[key]?.pending = nil
        turns[key] = nil
        problems[key] = nil
        removeEmpty(key)
        save()
    }
}
#endif

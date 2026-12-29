import Combine
import ConcertinoCore
import SwiftUI

/// The window can close while work continues. Keep a small projection of the
/// existing publishers with the store, never a turn, message, reply or error.
@MainActor final class ConversationActivity: ObservableObject {
    enum Section: Int, CaseIterable {
        case working, attention, recent
        var title: String {
            switch self {
            case .working: "In progress"
            case .attention: "Needs attention"
            case .recent: "Recent activity"
            }
        }
    }
    enum ID: Hashable {
        // A request UUID is scoped to the native caller and receiving client.
        case turn(String, Agent, UUID)
        case ensemble(UUID)

        var request: UUID {
            switch self {
            case .turn(_, _, let id), .ensemble(let id): id
            }
        }
    }
    enum Link: Equatable {
        case session(String, URL?)
        case start(ProjectResult)
        case group(UUID, UUID?, UUID)
        case ensemble(String)
        case project(String)
    }
    /// The composer key identifies a workspace shared by successive sends.
    /// Keep only this request's native receipt and first verified index file.
    struct ProjectResult: Equatable {
        let agent: Agent
        let path: String
        let projectID: String
        let targetID: String
        var file: URL?

        init?(_ delivery: ConversationOutbox.Delivery) {
            let turn = delivery.turn
            let expected = turn.agent == .codex ? turn.source.codexProjectID : turn.source.projectID
            guard turn.projectStart != nil, !delivery.phase.retryable,
                  let project = delivery.projectID, !project.isEmpty, expected == nil || project == expected,
                  turn.agent == .codex || expected != nil,
                  let target = delivery.targetID, target != turn.source.id, target.hasPrefix(turn.agent.rawValue + "/"),
                  URL(string: "concertino://session/" + target).flatMap(Session.id(from:)) == target else { return nil }
            agent = turn.agent
            path = turn.directory
            projectID = project
            targetID = target
        }

        @MainActor func session(in store: AppStore) -> Session? {
            guard store.workspace.enabledAgents.contains(agent), let target = store.sessionsByID[targetID],
                  target.agent == agent, file == nil || file == target.sourceFile,
                  target.roots.contains(path), target.supportsOriginalDesktop(in: path) else { return nil }
            if agent == .antigravity {
                guard target.projectID == projectID else { return nil }
            } else {
                guard target.codexProjectID == nil || target.codexProjectID == projectID,
                      store.library.codexProjectIDs[path].map({ $0 == [projectID] }) != false else { return nil }
            }
            return target
        }
    }
    struct GroupJump: Equatable {
        let token = UUID()
        let group: UUID
        let topic: UUID?
        let message: UUID
    }
    struct Destination: Equatable {
        let id: ID
        let generation: Int
        let link: Link
    }
    struct Entry: Identifiable, Equatable {
        let id: ID
        let section: Section
        let status: String
        let symbol: String
        let subtitle: String
        var link: Link?
        let date: Date?
    }

    static let limit = 16
    static let day: TimeInterval = 24 * 3600
    @Published private(set) var entries = [Entry]()
    private weak var store: AppStore?
    private var subscriptions = Set<AnyCancellable>()
    private var enabled: Set<Agent>
    private var outbox = [ID: Entry]()
    private var loops = [ID: Entry]()
    private var groups = [ID: Entry]()
    private var ensemble: Entry?
    private var recent = [ID: Entry]()

    init(enabled: Set<Agent>) { self.enabled = enabled }

    convenience init(store: AppStore) {
        self.init(enabled: store.workspace.enabledAgents)
        self.store = store
        let shelf = store.groups, studio = store.ensemble
        store.$workspace.map(\.enabledAgents).removeDuplicates().dropFirst().sink { [weak self, weak shelf] agents in
            self?.reset(agents)
            shelf?.activityJump = nil
            if let shelf, shelf.ready, shelf.issue == nil { self?.update(rooms: shelf.rooms) }
        }.store(in: &subscriptions)
        // Outbox deliveries have no timestamp. Only date a transition when
        // actually observed, never assign "now" to a previously completed send.
        var initial = true
        store.conversationOutbox.$deliveries.sink { [weak self] deliveries in
            self?.update(deliveries: deliveries, at: initial ? nil : Date())
            initial = false
        }.store(in: &subscriptions)
        store.$agentLoops.sink { [weak self] in self?.update(loops: $0) }.store(in: &subscriptions)
        shelf.$rooms.combineLatest(shelf.$ready, shelf.$issue).sink { [weak self] rooms, ready, issue in
            self?.update(rooms: ready && issue == nil ? rooms : [])
        }.store(in: &subscriptions)
        var firstPhase = true
        studio.$phase.sink { [weak self, weak studio] phase in
            defer { firstPhase = false }
            guard let run = studio?.run else { self?.update(ensemble: nil); return }
            self?.update(ensemble: Self.run(id: run.id, path: run.request.project.path,
                                            phase: phase, date: firstPhase ? run.started : Date()))
        }.store(in: &subscriptions)
    }

    func reset(_ agents: Set<Agent>) {
        enabled = agents
        outbox.removeAll()
        loops.removeAll()
        groups.removeAll()
        ensemble = nil
        recent.removeAll()
        entries.removeAll()
    }

    // Indexing can finish after a receipt has been dismissed or replaced.
    func refreshTargets(in store: AppStore) {
        var changed = false
        // The visible list may be filled by newer group replies. Bind all
        // retained local receipts, even those temporarily outside that list.
        for id in Set(recent.keys).union(outbox.keys) {
            guard case .start(var result) = (outbox[id] ?? recent[id])?.link, result.file == nil,
                  let target = result.session(in: store) else { continue }
            result.file = target.sourceFile
            outbox[id]?.link = .start(result)
            recent[id]?.link = .start(result)
            changed = true
        }
        if changed { rebuild(now: Date()) }
    }

    func update(deliveries: [String: ConversationOutbox.Delivery], at date: Date?) {
        var next = [ID: Entry]()
        for delivery in deliveries.values {
            let turn = delivery.turn
            guard enabled.contains(turn.agent), enabled.contains(turn.source.agent) else { continue }
            let id = ID.turn(turn.source.id, turn.agent, turn.id)
            let phase = delivery.phase
            let section: Section = switch phase {
            case .sending, .syncing: .working
            case .received, .unanswered: .recent
            case .error, .uncertain, .notSent: .attention
            }
            let link: Link?
            if var result = ProjectResult(delivery) {
                if case .start(let prior) = outbox[id]?.link {
                    result.file = prior.file
                    link = result == prior ? .start(prior) : nil
                } else {
                    result.file = store.flatMap { delivery.projectSession(in: $0)?.sourceFile }
                    link = .start(result)
                }
            } else if turn.projectStart != nil {
                link = delivery.targetID == nil && section != .recent ? .project(turn.directory) : nil
            } else if turn.isReply || section == .attention {
                // A retry or a restored draft lives in the sending session.
                link = .session(turn.source.id, turn.source.sourceFile)
            } else if let target = turn.target {
                link = delivery.targetID == nil || delivery.targetID == target.id ? .session(target.id, target.sourceFile) : nil
            } else if let target = delivery.targetID, target.hasPrefix(turn.agent.rawValue + "/") {
                link = .session(target, nil)
            } else {
                link = .project(turn.directory)
            }
            let handoff = turn.source.agent != turn.agent
            let stamp = outbox[id]?.status == phase.title ? outbox[id]?.date : date
            next[id] = Entry(id: id, section: section, status: phase.title,
                             symbol: handoff ? "arrow.left.arrow.right" : turn.isReply ? "arrowshape.turn.up.left" : "square.and.pencil",
                             subtitle: handoff ? turn.source.agent.name + " → " + turn.agent.name : turn.agent.name,
                             link: link, date: stamp)
        }
        outbox = next
        rebuild(now: date ?? Date())
    }

    func update(loops records: [AgentLoopRecord], now: Date = Date()) {
        loops.removeAll(keepingCapacity: true)
        for record in records {
            let from = record.direction.sourceAgent, to = record.direction.targetAgent
            guard enabled.contains(from), enabled.contains(to),
                  let caller = URL(string: record.callerURI).flatMap(Session.id(from:)),
                  caller.hasPrefix(from.rawValue + "/"), let request = UUID(uuidString: record.requestID) else { continue }
            let id = ID.turn(caller, to, request)
            guard loops[id]?.date ?? .distantPast < record.updatedAt else { continue }
            let link: Link?
            if let uri = record.targetURI {
                link = URL(string: uri).flatMap(Session.id(from:)).flatMap {
                    $0.hasPrefix(to.rawValue + "/") ? .session($0, nil) : nil
                }
            } else {
                link = record.projectPath.map(Link.project)
            }
            let phase = record.phase
            let status = switch phase {
            case .running: "Running"
            case .syncing: "Syncing"
            case .awaitingRetry: "Awaiting retry"
            case .completed: "Completed"
            case .replied: "Replied"
            case .endedWithoutReply: "Ended without reply"
            case .failed: "Failed"
            case .deliveryUnconfirmed: "Unconfirmed"
            }
            loops[id] = Entry(id: id, section: phase.isActive ? .working : phase.needsAttention ? .attention : .recent,
                              status: status, symbol: "arrow.left.arrow.right", subtitle: from.name + " → " + to.name,
                              link: link, date: record.updatedAt)
        }
        rebuild(now: now)
    }

    func update(rooms: [GroupRoom], now: Date = Date()) {
        groups.removeAll(keepingCapacity: true)
        for room in rooms {
            var replies = [UUID: [UUID: (id: UUID, date: Date)]]()
            var count = 0
            for message in room.messages.reversed() {
                if let author = message.author, let parent = message.replyTo {
                    guard let request = room.message(parent), request.topic == message.topic,
                          room.profile.member(author.id)?.sessionID == author.sessionID else { continue }
                    replies[parent, default: [:]][author.id] = (message.id, message.date)
                    continue
                }
                guard !message.receipts.isEmpty, room.profile.contains(topic: message.topic) else { continue }
                for receipt in message.receipts {
                    guard let member = room.profile.member(receipt.memberID), enabled.contains(member.agent) else { continue }
                    let section: Section = switch receipt.phase {
                    case .sending, .queued: .working
                    case .replied, .skipped, .ended: .recent
                    default: count == 0 ? .attention : .recent
                    }
                    let reply = receipt.phase == .replied ? replies[message.id]?[member.id] : nil
                    let date = reply?.date ?? message.date
                    guard section == .working || now.timeIntervalSince(date) < Self.day else { continue }
                    let id = ID.turn(member.sessionID, member.agent, receipt.id)
                    let target = receipt.phase == .replied ? reply?.id : message.id
                    groups[id] = Entry(id: id, section: section, status: receipt.phase.title,
                                       symbol: "person.2", subtitle: receipt.alias,
                                       link: target.map { .group(room.id, message.topic, $0) }, date: date)
                }
                // The shelf serializes a room. Only the newest request can be
                // live. Always finish it before bounding older receipts.
                count += 1
                if count >= Self.limit { break }
            }
            // Review is a state of the planner's own receipt. Use the topic
            // index so traffic elsewhere cannot evict an actionable plan.
            let topics: [UUID?] = [nil] + room.profile.topics.map(\.id)
            for topic in topics {
                guard let reply = room.lastReply(topic: topic), let plan = reply.proposal,
                      plan.matches(room.profile), plan.parts.allSatisfy({ part in
                          room.profile.member(part.memberID).map { enabled.contains($0.agent) } == true
                      }), let author = reply.author, enabled.contains(author.agent),
                      let request = reply.replyTo.flatMap(room.message),
                      let receipt = request.receipts.first(where: { $0.memberID == author.id }) else { continue }
                let id = ID.turn(author.sessionID, author.agent, receipt.id)
                groups[id] = Entry(id: id, section: .attention, status: "Review tasks", symbol: "person.2",
                                   subtitle: receipt.alias, link: .group(room.id, topic, reply.id), date: reply.date)
            }
        }
        rebuild(now: now)
    }

    static func run(id: UUID, path: String, phase: EnsembleStore.Phase, date: Date) -> Entry? {
        let stage: EnsembleFlow.Stage
        switch phase {
        case .idle: return nil
        case .designing: stage = .designing
        case .confirming: stage = .confirming
        case .working: stage = .working
        case .summarizing: stage = .summarizing
        case .done: stage = .done
        case .stopped: stage = .stopped
        case .failed: stage = .failed
        case .notSent: stage = .notSent
        }
        return Entry(id: .ensemble(id), section: phase.running ? .working : phase == .done || phase == .stopped ? .recent : .attention,
                     status: stage.title, symbol: "music.note.list", subtitle: "Ensemble", link: .ensemble(path), date: date)
    }

    func update(ensemble entry: Entry?, now: Date = Date()) {
        ensemble = enabled.count == Agent.allCases.count ? entry : nil
        rebuild(now: now)
    }

    private func rebuild(now: Date) {
        // Keep completed local sends after their composer is reused. Groups and
        // loop snapshots already have their own history and can be removed.
        var live = outbox
        if let ensemble { live[ensemble.id] = ensemble }
        for item in live.values { recent[item.id] = item.section == .recent ? item : nil }
        let cutoff = now.addingTimeInterval(-Self.day)
        let kept = recent.values.filter { ($0.date ?? .distantPast) > cutoff }.sorted(by: Self.newer).prefix(Self.limit)
        recent = Dictionary(uniqueKeysWithValues: kept.map { ($0.id, $0) })
        live.merge(recent) { current, _ in current }
        // A retry belongs to the composer. A late terminal receipt can resolve
        // an uncertain delivery, but stale progress cannot restart a shown send.
        for (id, item) in loops {
            if let local = live[id] {
                guard item.section == .recent,
                      (local.section == .recent && local.date == nil) ||
                      (local.section == .attention && (item.date ?? .distantPast) >= (local.date ?? .distantPast))
                else { continue }
            }
            live[id] = item
        }
        live.merge(groups) { _, group in group }
        var next = live.values.filter { $0.section != .recent }.sorted(by: Self.newer)
        next += live.values.filter { $0.section == .recent && ($0.date ?? .distantPast) > cutoff }
            .sorted(by: Self.newer).prefix(Self.limit)
        if entries != next { entries = next }
    }

    private static func newer(_ a: Entry, _ b: Entry) -> Bool {
        if a.section != b.section { return a.section.rawValue < b.section.rawValue }
        if a.date != b.date { return (a.date ?? .distantPast) > (b.date ?? .distantPast) }
        return a.id.request.uuidString < b.id.request.uuidString
    }

    func visible(hours: Int, now: Date = Date()) -> [Entry] {
        let cutoff = now.addingTimeInterval(-Double(hours) * 3600)
        return entries.filter { $0.section != .recent || ($0.date ?? .distantPast) > cutoff }
    }
}

extension AppStore {
    /// Resolve from today's index on every presentation and again on click.
    /// A desktop may create its ID well before the session is indexed.
    func activityDestination(_ item: ConversationActivity.Entry) -> ConversationActivity.Destination? {
        guard let link = item.link else { return nil }
        func destination(_ link: ConversationActivity.Link) -> ConversationActivity.Destination {
            .init(id: item.id, generation: sourceGeneration, link: link)
        }
        func project(_ path: String) -> ConversationActivity.Destination? {
            guard !path.isEmpty, projectsByPath[path] != nil, tree.group[path] != nil else { return nil }
            return destination(.project(path))
        }
        switch link {
        case .session(let id, let file):
            guard let session = sessionsByID[id], workspace.enabledAgents.contains(session.agent),
                  file == nil || file == session.sourceFile else { return nil }
            return destination(.session(id, session.sourceFile))
        case .group(let id, let topic, let message):
            guard groups.ready, groups.issue == nil, let room = groups.room(id),
                  room.profile.contains(topic: topic), let target = room.message(message), target.topic == topic,
                  case .turn(let caller, let agent, let request) = item.id, workspace.enabledAgents.contains(agent),
                  let parent = target.author == nil ? target : target.replyTo.flatMap(room.message),
                  parent.topic == topic, let receipt = parent.receipts.first(where: { $0.id == request }),
                  let member = room.profile.member(receipt.memberID), member.agent == agent, member.sessionID == caller,
                  (receipt.phase == .replied) == (target.author != nil) else { return nil }
            if let author = target.author, author.id != member.id || author.sessionID != caller { return nil }
            return destination(link)
        case .start(let result):
            if let session = result.session(in: self) {
                return destination(.session(session.id, session.sourceFile))
            }
            guard result.file == nil, item.section == .working, sessionsByID[result.targetID] == nil else { return nil }
            return project(result.path)
        case .project(let path):
            return project(path)
        case .ensemble(let path):
            if let run = ensemble.run, item.id == .ensemble(run.id),
               path == run.request.project.path, canCollaborate { return destination(link) }
            return project(path)
        }
    }

    func openConversationActivity(_ destination: ConversationActivity.Destination) {
        guard sourceGeneration == destination.generation,
              let item = conversationActivity.entries.first(where: { $0.id == destination.id }),
              activityDestination(item) == destination else { return }
        switch destination.link {
        case .session(let id, _): openInLibrary(id, rememberRoute: true)
        case .group(let id, let topic, let message):
            openDetail(.groups(id)) { store in
                guard store.activityDestination(item) == destination else { return }
                store.groups.lastTopic[id] = topic
                store.groups.activityJump = .init(group: id, topic: topic, message: message)
            }
        case .project(let path): openDetail(.project(path))
        case .ensemble(let path): openDetail(.ensemble(path))
        case .start: break
        }
    }
}

@MainActor struct ConversationActivityButton: View {
    let store: AppStore
    @ObservedObject var activity: ConversationActivity
    let open: (ConversationActivity.Destination) -> Void
    @Environment(\.appLanguage) private var lang
    @ViewState private var showing = false

    var body: some View {
        let working = activity.entries.filter { $0.section == .working }.count
        let pending = activity.entries.filter { $0.section == .attention }.count
        let title = lang.text("Conversation activity")
        let summary = lang.text("In progress") + " " + lang.number(working)
            + " · " + lang.text("Needs attention") + " " + lang.number(pending)
        HeaderIconButton(action: { showing.toggle() }) {
            Image(systemName: "bubble.left.and.bubble.right")
                .overlay(alignment: .topTrailing) {
                    if pending + working > 0 {
                        Image(systemName: pending > 0 ? "exclamationmark.circle.fill" : "circle.fill")
                            .font(.system(size: pending > 0 ? 10 : 6, weight: .semibold))
                            .background(.background, in: Circle().inset(by: -1.5))
                            .offset(x: 3, y: -2)
                    }
                }
                .symbolRenderingMode(.monochrome)
        }
        .help(title + "\n" + summary)
        .accessibilityLabel(title)
        .accessibilityValue(summary)
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            ConversationActivityPanel(store: store, activity: activity) { destination in
                showing = false
                open(destination)
            }
        }
    }
}

@MainActor private struct ConversationActivityPanel: View {
    @ObservedObject var store: AppStore
    @ObservedObject var activity: ConversationActivity
    let open: (ConversationActivity.Destination) -> Void
    @Environment(\.appLanguage) private var lang
    @ViewState private var hours = 24

    var body: some View {
        let rows = activity.visible(hours: hours)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(lang.text("Conversation activity")).font(.headline)
                Spacer()
                Picker(lang.text("Recent activity"), selection: $hours) {
                    Text(lang.text("Last hour")).tag(1)
                    Text(lang.text("Last 6 hours")).tag(6)
                    Text(lang.text("Last 24 hours")).tag(24)
                }
                .pickerStyle(.menu).labelsHidden().controlSize(.small).fixedSize()
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            Divider()
            if rows.isEmpty {
                Text(lang.text("No activity in this period"))
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 30)
            } else if rows.count > 6 {
                ScrollView { list(rows) }.frame(height: 390)
            } else {
                list(rows)
            }
        }
        .frame(width: 358)
    }

    private func list(_ rows: [ConversationActivity.Entry]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(ConversationActivity.Section.allCases, id: \.rawValue) { section in
                let items = rows.filter { $0.section == section }
                if !items.isEmpty {
                    Text(lang.text(section.title)).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.top, 6)
                    ForEach(items) { item in
                        if let destination = store.activityDestination(item) {
                            Button { open(destination) } label: {
                                row(item, link: destination.link)
                            }.buttonStyle(DetailRowStyle())
                        } else {
                            row(item, link: nil)
                        }
                    }
                }
            }
        }.padding(8)
    }

    private func title(_ link: ConversationActivity.Link?, for item: ConversationActivity.Entry) -> String {
        switch link {
        case .session(let id, _): return store.sessionsByID[id]?.displayTitle(in: lang) ?? lang.text("Conversation")
        case .group(let id, let topic, _):
            guard let profile = store.groups.room(id)?.profile else { return lang.text("Groups") }
            let name = profile.topics.first { $0.id == topic }?.title
            return name.map { profile.title + " · " + $0 } ?? profile.title
        case .project(let path), .ensemble(let path): return store.tree.label(path)
        default: return item.symbol == "square.and.pencil" ? lang.text("New conversation") : lang.text("Conversation")
        }
    }

    private func row(_ item: ConversationActivity.Entry, link: ConversationActivity.Link?) -> some View {
        let name = title(link, for: item)
        let source = if case .ensemble = item.id { lang.text("Ensemble") } else { item.subtitle }
        return HStack(spacing: 9) {
            Image(systemName: item.symbol).frame(width: 18).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: name).font(.body.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 0)
                    if let date = item.date {
                        Text(verbatim: lang.compactDateOrTime(date, relativeTo: Date()))
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                            .accessibilityLabel(lang.timestamp(date))
                    }
                }
                Text(verbatim: source + " · " + lang.text(item.status))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            if link != nil {
                Image(systemName: "chevron.forward").font(.caption2.weight(.medium))
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .help([name, source, lang.text(item.status), item.date.map(lang.timestamp)].compactMap { $0 }.joined(separator: "\n"))
    }
}

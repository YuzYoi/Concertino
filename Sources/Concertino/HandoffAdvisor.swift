import SwiftUI
import ConcertinoCore

enum HandoffTask: String, CaseIterable {
    case resume = "Continue work", review = "Independent review", investigate = "Investigate"
}

/// Quotas are provider windows, not token counts. Never compare stale reports,
/// distinct model groups or different windows as if they were the same budget.
struct HandoffCapacity: Equatable {
    let windows: [Int: Double]
    var remaining: Double? { windows.values.min() }

    init(_ readings: [Quota], agent: Agent, cached: Bool, now: Date) {
        let candidates = readings.filter {
            [300, 10080].contains($0.minutes) && (0...100).contains($0.usedPercent) &&
            (agent != .antigravity || Quota.isGeminiGroup($0.group)) &&
            !$0.isLastKnown(at: now, cached: cached) && !$0.hasEnded(at: now)
        }
        guard Set(candidates.map(\.displayGroup)).count <= 1 else { windows = [:]; return }
        windows = Dictionary(candidates.map { ($0.minutes, $0.remainingPercent) }, uniquingKeysWith: min)
    }

    func hasRoom(comparedTo other: Self) -> Bool {
        guard let floor = remaining, floor >= 25, let otherFloor = other.remaining, otherFloor <= 15 else { return false }
        return other.windows.contains { minutes, left in
            left == otherFloor && (windows[minutes] ?? 0) >= left + 20
        }
    }
}

struct HandoffAdvice: Equatable {
    let recipient: Agent?
    let reason: String
    let model: String?
    let continuation: String?

    init(task: HandoffTask, session: Session, path: String, connected: Bool, peers: [Session],
         capacity: [Agent: HandoffCapacity], loops: [AgentLoopRecord]) {
        let current = session.agent
        let other: Agent = current == .codex ? .antigravity : .codex
        let origin = session.link.absoluteString
        // A recommendation may cite shared context only when the draft
        // can unambiguously name the same conversation.
        let peer = peers.count == 1 && task != .review ? peers.first?.link.absoluteString : nil
        let recent = loops.filter { $0.projectPath == path && $0.direction.targetAgent == other && $0.surface == "desktop" }
            .sorted { $0.updatedAt > $1.updatedAt }
        let compatible = recent.first { $0.phase == .completed && $0.isIndependentReview == (task == .review) }
        model = compatible?.model
        let source = capacity[current], target = capacity[other]
        let fallback: Agent? = task != .review && source?.remaining != 0 ? current : nil
        let related = loops.filter { $0.callerURI == origin || $0.targetURI == origin }
        let last = related.max { $0.updatedAt < $1.updatedAt }
        if !session.roots.contains(path) || !session.canLink {
            recipient = nil
            reason = "Session source unverified"
        } else if related.contains(where: { $0.phase.isActive }) {
            recipient = nil
            reason = "Turn in progress"
        } else if last?.phase == .deliveryUnconfirmed || last?.phase == .awaitingRetry {
            recipient = nil
            reason = "Confirm the last handoff before starting another."
        } else if related.contains(where: { $0.targetURI == origin && $0.isIndependentReview }) {
            recipient = nil
            reason = "Return to the original conversation for a new handoff."
        } else if !connected {
            recipient = fallback
            reason = "Connect both desktop clients before handing off."
        } else if target?.remaining == 0 {
            recipient = fallback
            reason = "The other assistant has no quota left."
        } else if let remaining = target?.remaining, remaining < 1 {
            recipient = fallback
            reason = "The other assistant has less than 1% left."
        } else if task == .review {
            recipient = other
            reason = "Use a fresh conversation for an independent read-only review."
        } else if source?.remaining == 0 {
            recipient = (target?.remaining ?? 0) > 0 ? other : nil
            reason = recipient == nil ? "Refresh quotas before switching." : "The current assistant has no quota left."
        } else if recent.first?.phase == .failed || recent.first?.phase == .endedWithoutReply {
            recipient = current
            reason = "The most recent handoff to this assistant failed."
        } else if let source, target?.hasRoom(comparedTo: source) == true {
            recipient = other
            reason = "The other assistant has more room in the same quota window."
        } else if task == .investigate, let peer, (target?.remaining ?? 0) >= 25,
                  recent.contains(where: { $0.phase == .completed && !$0.isIndependentReview &&
                      $0.callerURI == origin && $0.targetURI == peer }) {
            recipient = other
            reason = "A linked assistant has context and a recent successful handoff."
        } else {
            recipient = current
            reason = "Keep the context of the current conversation."
        }
        continuation = recipient == other ? peer : nil
    }
}

enum HandoffChoice: Equatable {
    case original, fresh, linked(String)

    func resolve(source: Session, peers: [Session], review: Bool) -> ConversationTurn.Destination? {
        if review { return self == .fresh ? .newConversation(review: true) : nil }
        switch self {
        case .original: return .original
        case .fresh: return .newConversation(review: false)
        case .linked(let id): return peers.first { $0.id == id && $0.agent != source.agent }.map(ConversationTurn.Destination.linked)
        }
    }
}

struct HandoffAdvisor: View {
    let path: String
    let session: Session
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @StateObject private var model = NotebookModel()
    @ViewState private var task: HandoffTask = .review
    @ViewState private var scope = ""
    @ViewState private var included = Set<UUID>()
    @Environment(\.dismiss) private var dismiss
    @ViewState private var choice: HandoffChoice?
    @ViewState private var sending = false
    @ViewState private var problem: String?
    @ViewState private var turns: [AgentLoopRecord]?
    @FocusState private var editing: Bool

    private var context: [Session] {
        store.linked(to: session).compactMap { pair -> Session? in
            guard let peer = session.agent == .codex ? pair.antigravity : pair.codex,
                  peer.roots.contains(path), peer.canLink,
                  SessionContinuation(pair: pair, connections: store.desktopConnections,
                                      links: store.projectLinks, turns: store.agentLoops) == .desktop else { return nil }
            return peer
        }
    }

    private var connected: Bool {
        guard store.isProjectConnected(path), let source = store.sessionsByID[session.id],
              source.roots.contains(path), source.canLink else { return false }
        if source.agent == .antigravity {
            guard source.isAntigravityDesktop, let project = source.projectID,
                  store.desktopConnections[path] == .connected(project) else { return false }
        }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LibraryPanelHeader(title: "Plan a handoff")
            Text(verbatim: session.clientName + " · " + session.displayTitle(in: lang))
                .foregroundStyle(.secondary).lineLimit(1)
            SettingsModePicker(selection: $task, modes: HandoffTask.allCases,
                               label: lang.text("Task"), symbol: nil, title: { lang.text($0.rawValue) })
            if let turns {
                TimelineView(.periodic(from: .now, by: 60)) { clock in
                    plan(now: clock.date, turns: turns)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                DetailLoadingIndicator()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(22).frame(width: 552, height: 460, alignment: .topLeading).background(Surface.paper)
        .disabled(sending)
        .interactiveDismissDisabled(sending)
        .task {
            await model.load(path)
            turns = await Task.detached(priority: .utility) {
                AgentTurnMonitor.snapshot(limit: 100, since: Date().addingTimeInterval(-7 * 86400),
                                          includingPendingReviews: true)
            }.value
        }
    }

    private func plan(now: Date, turns: [AgentLoopRecord]) -> some View {
        let capacity = Dictionary(uniqueKeysWithValues: Agent.allCases.map { agent in
            (agent, HandoffCapacity(store.readings(for: agent, at: now), agent: agent,
                                    cached: store.usesCachedQuota(for: agent), now: now))
        })
        let live = Set(store.agentLoops.map(\.id))
        let peers = context
        let advice = HandoffAdvice(task: task, session: session, path: path, connected: connected, peers: peers,
                                   capacity: capacity, loops: store.agentLoops + turns.filter { !live.contains($0.id) })
        let other: Agent = session.agent == .codex ? .antigravity : .codex
        let recommended: HandoffChoice = advice.recipient == session.agent ? .original
            : peers.first(where: { $0.link.absoluteString == advice.continuation }).map { .linked($0.id) } ?? .fresh
        let selected: HandoffChoice = task == .review ? .fresh : choice ?? recommended
        let destination = selected.resolve(source: session, peers: peers, review: task == .review)
        let canSwitch = connected && (capacity[other]?.remaining ?? 100) >= 1
        let allowed = selected == .original ? capacity[session.agent]?.remaining != 0 : canSwitch
        let recipient = selected == .original ? session.agent : other
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                if advice.recipient != nil && task != .review {
                    InlineValueMenu(title: lang.text("Destination"), value: label(selected, peers: peers, other: other)) {
                        Button(label(.original, peers: peers, other: other)) { choose(.original) }
                            .disabled(capacity[session.agent]?.remaining == 0)
                        if canSwitch {
                            Divider()
                            Button(label(.fresh, peers: peers, other: other)) { choose(.fresh) }
                            ForEach(peers) { peer in
                                Button(label(.linked(peer.id), peers: peers, other: other)) { choose(.linked(peer.id)) }
                            }
                        }
                    }
                } else {
                    Text(advice.recipient == nil ? lang.text("Hold off") : label(.fresh, peers: peers, other: other))
                        .font(AppTypography.sectionTitle).lineLimit(1)
                }
                Spacer()
                ForEach(Agent.allCases, id: \.self) { agent in
                    let remaining = capacity[agent]?.remaining.map { lang.quotaPercent($0) } ?? "—"
                    Text(verbatim: (agent == .codex ? "Codex" : "Gemini") + " " + remaining)
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }
            }.frame(minHeight: 26).help(lang.text("Lowest fresh quota remaining. A dash means unknown."))
            VStack(alignment: .leading, spacing: 3) {
                Text(lang.text(selected == recommended || advice.recipient == nil ? advice.reason : "You chose the destination."))
                    .font(.callout).lineLimit(2)
                if let name = advice.model, recipient != session.agent, advice.recipient != nil {
                    let detail = lang.text("Last used for this task in the project · %@", name)
                    Text(detail).font(.caption).lineLimit(1).help(detail)
                }
            }.foregroundStyle(.secondary).frame(minHeight: 34, alignment: .topLeading)
            Hairline()
            if advice.recipient != nil, let destination, allowed {
                draft(recipient, destination: destination)
            } else if !connected {
                Button(lang.text("Connection details")) {
                    dismiss()
                    store.openSettings(.general)
                }.buttonStyle(InlineActionStyle(appearance: .tinted))
            } else if advice.recipient != nil {
                Text(lang.text("The calling project or session link has changed.")).foregroundStyle(.secondary)
            }
        }
        // Freeze the proposed destination while the user types, even on a quota refresh.
        .onAppear { if choice == nil, advice.recipient != nil { choice = recommended } }
        .onChange(of: task) { choose(recommended) }
        .onChange(of: advice.recipient) { _, value in if choice == nil, value != nil { choose(recommended) } }
    }

    private func choose(_ target: HandoffChoice) {
        included.removeAll()
        problem = nil
        choice = target
    }

    private func label(_ choice: HandoffChoice, peers: [Session], other: Agent) -> String {
        switch choice {
        case .original: return lang.text("%@ · This session", session.clientName)
        case .fresh: return lang.text("%@ · New session", other.name)
        case .linked(let id):
            guard let peer = peers.first(where: { $0.id == id }) else { return lang.text("Session source unverified") }
            return peer.clientName + " · " + peer.displayTitle(in: lang)
        }
    }

    private func draft(_ recipient: Agent, destination: ConversationTurn.Destination) -> some View {
        let sessionIDs = Set(store.projectsByPath[path]?.sessions.map(\.id) ?? [])
        let notes = model.book?.draft(for: recipient, enabled: store.workspace.enabledAgents, sourceIDs: sessionIDs) ?? []
        let selected = notes.filter { included.contains($0.id) }
        let text = scope.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines = [text]
        if task == .investigate { lines.insert(lang.text("Investigate the cause and report the evidence."), at: 0) }
        if recipient != session.agent && task != .review {
            // Show the exact reference before dispatch. A review stays independent,
            // and no conversation transcript is silently appended to the task.
            lines.append(lang.text("Source session · %@", session.link.absoluteString))
        }
        if !selected.isEmpty {
            lines.append(lang.text("Project notes for reference only"))
            lines += selected.map { "• " + lang.text($0.kind.rawValue) + " · " + $0.text }
        }
        let request = lines.joined(separator: "\n")
        let turn = text.isEmpty ? nil : try? ConversationTurn(source: session, project: path, destination: destination, prompt: request)
        let tooLong = ((try? turn?.preview) ?? request).utf8.count > 12_000
        return VStack(alignment: .leading, spacing: 9) {
            TextField("", text: $scope, prompt: Text(lang.text("Describe the task")).foregroundColor(.secondary), axis: .vertical)
                .focused($editing).accessibilityLabel(lang.text("Describe the task"))
                .textFieldStyle(.plain).lineLimit(1...3).padding(9)
                .overlay {
                    RoundedRectangle(cornerRadius: 9).strokeBorder(editing ? Color.accentColor : Surface.rule,
                                                                   lineWidth: editing ? 1.5 : 1).allowsHitTesting(false)
                }
            HStack {
                Text(lang.text("Message preview")).font(AppTypography.sectionTitle)
                Spacer()
                if !notes.isEmpty {
                    InlineValueMenu(title: lang.text("Project memory"),
                                    value: lang.text("Project memory · %@", lang.number(selected.count))) {
                        ForEach(notes) { note in
                            Toggle(String(note.text.prefix(65)), isOn: Binding(get: { included.contains(note.id) }, set: { on in
                                if on { included.insert(note.id) } else { included.remove(note.id) }
                            }))
                        }
                    }
                }
            }.frame(minHeight: 26)
            DetailScrollView {
                Text(verbatim: (try? turn?.preview) ?? request).textSelection(.enabled).lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: .infinity)
            HStack {
                let hint = tooLong ? "Shorten the task or include fewer notes." :
                    (problem ?? model.failure ?? (recipient == session.agent ? "Continue in this conversation." : "Send the preview and link the two sessions."))
                Text(lang.text(hint)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button(lang.text("Send to %@", recipient.name)) {
                    guard let turn, !sending else { return }
                    send(turn, selected: selected)
                }
                .buttonStyle(InlineActionStyle(appearance: .primary, inset: 12))
                .fixedSize()
                .disabled(turn == nil || tooLong || sending || selected.count != included.count)
            }
        }
    }

    private func send(_ turn: ConversationTurn, selected: [ProjectNote]) {
        sending = true
        problem = nil
        let path = path
        Task { @MainActor in
            defer { sending = false }
            if !selected.isEmpty {
                let latest = await Task.detached { try? ProjectNotebook.load(project: path) }.value
                let ids = Set(store.projectsByPath[path]?.sessions.map(\.id) ?? [])
                let notes = latest?.draft(for: turn.agent, enabled: store.workspace.enabledAgents, sourceIDs: ids) ?? []
                guard selected.allSatisfy({ notes.contains($0) }) else {
                    problem = "Project memory has changed. Reload before editing."
                    included.removeAll()
                    await model.load(path)
                    return
                }
            }
            guard turn.isReply || connected else { problem = "Connect both desktop clients before handing off."; return }
            guard store.conversationOutbox.send(turn, store: store) else {
                problem = "Check the previous delivery first."
                return
            }
            dismiss()
        }
    }
}

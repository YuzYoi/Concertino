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

struct HandoffAdvisor: View {
    let path: String
    let session: Session
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @StateObject private var model = NotebookModel()
    @ViewState private var task: HandoffTask = .review
    @ViewState private var scope = ""
    @ViewState private var included = Set<UUID>()
    @ViewState private var copied: String?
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
        let advice = HandoffAdvice(task: task, session: session, path: path, connected: connected, peers: context,
                                   capacity: capacity, loops: store.agentLoops + turns.filter { !live.contains($0.id) })
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(advice.recipient?.name ?? lang.text("Hold off")).font(AppTypography.sectionTitle)
                Spacer()
                ForEach(Agent.allCases, id: \.self) { agent in
                    let remaining = capacity[agent]?.remaining.map { lang.quotaPercent($0) } ?? "—"
                    Text(verbatim: (agent == .codex ? "Codex" : "Gemini") + " " + remaining)
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
            }.help(lang.text("Lowest fresh quota remaining. A dash means unknown."))
            VStack(alignment: .leading, spacing: 4) {
                Text(lang.text(advice.reason)).font(.callout)
                if let name = advice.model, let recipient = advice.recipient, recipient != session.agent {
                    let detail = lang.text("Last used for this task in the project · %@", name)
                    Text(detail).font(.caption).lineLimit(1).help(detail)
                }
            }
            .foregroundStyle(.secondary)
            // Reserve both lines even when this task has no previous model.
            .frame(minHeight: 36, alignment: .topLeading)
            if let recipient = advice.recipient {
                Hairline()
                draft(recipient, peer: advice.continuation)
            }
        }
        .onChange(of: advice.recipient) { included.removeAll() }
        .onChange(of: task) { included.removeAll() }
    }

    private func draft(_ recipient: Agent, peer: String?) -> some View {
        let sessionIDs = Set(store.projectsByPath[path]?.sessions.map(\.id) ?? [])
        let notes = model.book?.draft(for: recipient, enabled: store.workspace.enabledAgents, sourceIDs: sessionIDs) ?? []
        let selected = notes.filter { included.contains($0.id) }
        let request = text(recipient, peer: peer, notes: selected)
        let tooLong = request.utf8.count > 12_000
        return VStack(alignment: .leading, spacing: 10) {
            TextField("", text: $scope, prompt: Text(lang.text("Describe the task")).foregroundColor(.secondary), axis: .vertical)
                .focused($editing).accessibilityLabel(lang.text("Describe the task"))
                .textFieldStyle(.plain).lineLimit(1...3).padding(9)
                .overlay {
                    RoundedRectangle(cornerRadius: 9).strokeBorder(editing ? Color.accentColor : Surface.rule,
                                                                   lineWidth: editing ? 1.5 : 1).allowsHitTesting(false)
                }
            if let failure = model.failure {
                Text(lang.text(failure)).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text(lang.text("Draft preview")).font(AppTypography.sectionTitle)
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
            }
            .frame(minHeight: 26)
            DetailScrollView {
                Text(verbatim: request).textSelection(.enabled).lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: .infinity)
            HStack {
                Text(lang.text(tooLong ? "Shorten the task or include fewer notes." :
                                    "Paste this into the original conversation to confirm."))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(lang.text(copied == request ? "Copied" : "Copy draft")) {
                    store.copy(request, feedback: "Copied")
                    copied = request
                }
                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                .disabled(scope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || tooLong)
            }
        }
    }

    private func text(_ recipient: Agent, peer: String?, notes: [ProjectNote]) -> String {
        let lead: String
        if recipient == session.agent { lead = lang.text("Continue in this conversation.") }
        else if task == .review { lead = lang.text("Ask %@ for an independent read-only review in a new chat. Report evidence and limitations.", recipient.name) }
        else if let peer { lead = lang.text("Continue with %@ in the linked conversation %@.", recipient.name, peer) }
        else { lead = lang.text("Ask %@ to take over in a new conversation.", recipient.name) }
        var lines = [lead, scope.trimmingCharacters(in: .whitespacesAndNewlines)]
        if !notes.isEmpty {
            lines.append(lang.text("Project notes for reference only"))
            lines += notes.map { "• " + lang.text($0.kind.rawValue) + " · " + $0.text }
        }
        return lines.joined(separator: "\n")
    }
}

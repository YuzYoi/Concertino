import AppKit
import SwiftUI
import ConcertinoCore

struct LiveLoopsCard: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var store: AppStore
    @ViewState private var expanded = false
    @ViewState private var showHelp = false

    private struct ResolvedHandoff: Identifiable {
        let record: AgentLoopRecord
        let caller: Session?
        let target: Session?
        var id: String { record.id }
    }

    private var handoffs: [ResolvedHandoff] {
        let byID = store.sessionsByID
        return store.agentLoops.compactMap { record in
            let caller = URL(string: record.callerURI).flatMap(Session.id(from:)).flatMap { byID[$0] }
            let target = record.targetURI.flatMap(URL.init(string:)).flatMap(Session.id(from:)).flatMap { byID[$0] }
            if !record.phase.isActive {
                if caller?.archived == true || target?.archived == true { return nil }
                if caller == nil && target == nil { return nil }
            }
            return ResolvedHandoff(record: record, caller: caller, target: target)
        }
    }

    var body: some View {
        let items = handoffs
        let activeCount = items.filter(\.record.phase.isActive).count
        // The monitor places active turns first, then problems, then completed turns.
        let needsAttention = items.contains { $0.record.phase.needsAttention }
        let previewCount = max(2, activeCount + (needsAttention ? 1 : 0))
        let visible = expanded ? items : Array(items.prefix(previewCount))
        let hiddenCount = max(0, items.count - previewCount)
        let tint = activeCount > 0 ? AppPalette.emerald : AppPalette.iris
        let connected = store.connectedProjectCount > 0

        return SectionCard(accentTint: tint) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    CardIcon(kind: .handoffs, color: tint)
                    Text(lang.text("Handoffs")).font(.headline).lineLimit(1)
                    Spacer(minLength: 6)
                    if activeCount > 0 {
                        SummaryLabel(
                            text: lang.text("%@ active", lang.number(activeCount)),
                            dot: AppPalette.emerald
                        )
                    } else if !items.isEmpty {
                        SummaryLabel(text: lang.text("Last 24 hours"))
                    } else if connected {
                        SummaryLabel(text: lang.text("Idle"))
                    }
                    helpButton
                }

                if items.isEmpty {
                    Text(lang.text("Ask Codex or Antigravity for an independent review in a connected project chat."))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if activeCount > 0 {
                    TimelineView(.periodic(from: .now, by: 1)) { clock in
                        rows(visible, at: clock.date)
                    }
                } else {
                    rows(visible, at: Date())
                }

                if hiddenCount > 0 {
                    ExpandListButton(expanded: $expanded, hiddenCount: hiddenCount)
                }

                if !connected, let firstProject = store.library.projects.first {
                    connectButton(firstProject)
                }
            }
        }
        .animation(reduceMotion ? nil : AppMotion.interactive, value: items.map(\.id))
    }

    private var helpButton: some View {
        Button { showHelp.toggle() } label: {
            Image(systemName: "questionmark").font(.callout.weight(.medium)).frame(width: 16)
        }
        .buttonStyle(InlineActionStyle(glass: true, inset: 6))
        .accessibilityLabel(lang.text("How handoffs work"))
        .help(lang.text("How handoffs work"))
        .popover(isPresented: $showHelp) {
            VStack(alignment: .leading, spacing: 8) {
                Text(lang.text("How handoffs work")).font(.headline)
                Text(lang.text("Ask for an independent review or a second round of testing in your project chat. The other agent checks the work in its own chat. The first agent reads the reply and compares findings. Reading may need your approval."))
                Text(lang.text("You can continue in either app. The open button goes to the Codex thread or the Antigravity project.")).foregroundStyle(.secondary)
            }
            .frame(width: 270, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
        }
    }

    private func connectButton(_ project: Project) -> some View {
        Button { store.select(.project(project.path), recordHistory: true) } label: {
            Label(lang.text("Connect a project"), systemImage: "link.badge.plus")
                .font(.callout.weight(.medium)).foregroundStyle(Color.accentColor)
        }
        .buttonStyle(InlineActionStyle(glass: true, inset: 10))
    }

    private func rows(_ items: [ResolvedHandoff], at now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(items) { item in
                HandoffRow(record: item.record, caller: item.caller, target: item.target, now: now)
            }
        }
    }
}

private struct HandoffRow: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorScheme) private var scheme
    @EnvironmentObject private var store: AppStore
    let record: AgentLoopRecord
    let caller: Session?
    let target: Session?
    let now: Date

    private var statusColor: Color {
        switch record.phase {
        case .running: scheme == .light ? Color(red: 0.01, green: 0.44, blue: 0.28) : AppPalette.emerald
        case .syncing, .awaitingRetry: AppPalette.amber
        case .endedWithoutReply: .secondary
        case .completed: .secondary
        case .failed: AppPalette.coral
        case .deliveryUnconfirmed: AppPalette.amber
        }
    }

    private var openLabel: String {
        record.direction.targetAgent == .antigravity
            ? lang.text("Open project in Antigravity")
            : lang.text("Open in %@", record.direction.targetAgent.name)
    }

    private var statusLabel: String {
        switch record.phase {
        case .running:
            let elapsed = max(0, Int(now.timeIntervalSince(record.startedAt)))
            return lang.text("Running · %@s", lang.number(elapsed))
        case .syncing:
            return lang.text("Syncing")
        case .awaitingRetry:
            return lang.text("Awaiting retry")
        case .endedWithoutReply:
            return lang.text("Ended without reply")
        case .completed:
            let secs = Int(record.updatedAt.timeIntervalSince(record.startedAt))
            return secs >= 2 ? lang.text("Completed · %@s", lang.number(secs)) : lang.text("Completed")
        case .failed:
            return lang.text("Failed")
        case .deliveryUnconfirmed:
            return lang.text("Unconfirmed")
        }
    }

    private var projectLabel: String? {
        let root = record.projectPath ?? target?.roots.first ?? caller?.roots.first
        return root.map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    private var summaryText: String? {
        if record.phase.isActive, let prompt = record.promptPreview, !prompt.isEmpty {
            return record.isIndependentReview ? lang.text("Independent review · %@", prompt) : prompt
        }
        if let title = target?.title, !title.isEmpty, title != "Untitled session" {
            return title
        }
        if let title = caller?.title, !title.isEmpty, title != "Untitled session" {
            return title
        }
        return record.promptPreview
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if record.phase == .running {
                    PulsingDot(color: AppPalette.emerald)
                } else {
                    Circle().fill(statusColor.opacity(0.85)).frame(width: 6, height: 6)
                }
                HStack(spacing: 4) {
                    AgentIcon(agent: record.direction.sourceAgent, size: 13)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    AgentIcon(agent: record.direction.targetAgent, size: 13)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(lang.text("From %@ to %@", record.direction.sourceAgent.name, record.direction.targetAgent.name))
                if let projectLabel {
                    Text(verbatim: projectLabel)
                        .font(.caption.weight(.semibold)).foregroundStyle(.primary)
                        .lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 6)
                Text(statusLabel)
                    .font(.caption2.weight(record.phase.isActive ? .semibold : .medium))
                    .foregroundStyle(record.phase.isActive ? statusColor : .secondary)
                    .monospacedDigit().lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            if let error = record.error, record.phase == .failed {
                Text(verbatim: error)
                    .font(.caption).foregroundStyle(AppPalette.coral)
                    .lineLimit(2)
            } else if let summaryText {
                Text(verbatim: summaryText)
                    .font(.caption).foregroundStyle(.primary.opacity(0.82))
                    .lineLimit(1).truncationMode(.tail)
            }

            GlassControlGroup(spacing: 5) {
                if !record.phase.isActive {
                    ViewThatFits(in: .horizontal) {
                        Text(lang.timestamp(record.updatedAt)).fixedSize()
                        Text(lang.compactDateOrTime(record.updatedAt, relativeTo: now))
                    }
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    .help(lang.timestamp(record.updatedAt))
                } else if let model = record.model {
                    Text(verbatim: model).font(.caption2).foregroundStyle(.secondary).lineLimit(1).help(model)
                }
                Spacer(minLength: 4)
                if let callerURL = URL(string: record.callerURI) {
                    sessionButton(agent: record.direction.sourceAgent, url: callerURL, title: caller?.title)
                }
                if let targetString = record.targetURI, let targetURL = URL(string: targetString) {
                    sessionButton(agent: record.direction.targetAgent, url: targetURL, title: target?.title)
                }
                if let nativeLink = target?.originalLink {
                    Button { NSWorkspace.shared.open(nativeLink) } label: {
                        Image(systemName: "arrow.up.forward.app")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                            .frame(width: 14)
                    }
                    .buttonStyle(InlineActionStyle(glass: true, inset: 7))
                    .accessibilityLabel(openLabel)
                    .help(openLabel)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(record.phase.isActive ? AppPalette.emerald.opacity(0.055) : Surface.innerTile)
        )
        .overlay {
            if record.phase.isActive {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(AppPalette.emerald.opacity(0.18), lineWidth: 0.5)
            }
        }
        .contextMenu {
            Button(lang.text("Copy session link")) {
                store.copy(record.targetURI ?? record.callerURI, feedback: "Session link copied")
            }
            if let nativeLink = target?.originalLink {
                Button(openLabel) { NSWorkspace.shared.open(nativeLink) }
            }
        }
    }

    private func sessionButton(agent: Agent, url: URL, title: String?) -> some View {
        let label = lang.text("View %@ in Concertino", agent.name)
        return Button { store.receive(url) } label: {
            Text(verbatim: agent.name).font(.caption.weight(.medium))
                .foregroundStyle(Color.accentColor).fixedSize()
        }
        .buttonStyle(InlineActionStyle(glass: true, inset: 9))
        .accessibilityLabel(label)
        .help(title.map { label + "\n" + $0 } ?? label)
    }
}

private struct PulsingDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let color: Color
    @ViewState private var pulsing = false

    var body: some View {
        ZStack {
            if !reduceMotion {
                Circle()
                    .fill(color.opacity(0.32))
                    .frame(width: 11, height: 11)
                    .scaleEffect(pulsing ? 1.35 : 0.75)
                    .opacity(pulsing ? 0 : 0.8)
                    .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: pulsing)
            }
            Circle().fill(color).frame(width: 7, height: 7)
        }
        .frame(width: 11, height: 11)
        .onAppear { pulsing = true }
    }
}

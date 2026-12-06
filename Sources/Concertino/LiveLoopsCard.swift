import SwiftUI
import ConcertinoCore

struct LiveLoopsCard: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var store: AppStore

    private var loops: [AgentLoopRecord] { store.agentLoops }
    private var activeCount: Int { loops.filter(\.phase.isActive).count }

    var body: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(activeCount > 0 ? .green : .secondary)
                    Text(lang.text("Agent loops")).font(.headline)
                    if activeCount > 0 {
                        HStack(spacing: 5) {
                            PulsingDot(color: .green)
                            Text(lang.text("%@ active", lang.number(activeCount)))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.green)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Color.green.opacity(0.12), in: Capsule())
                    }
                    Spacer()
                    if !loops.isEmpty {
                        Text(lang.text("Last 24 hours"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                if loops.isEmpty {
                    Text(lang.text("No recent Codex and Antigravity handoffs. Ask either agent in a connected project to start or continue a chat in the other."))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if activeCount > 0 {
                    TimelineView(.periodic(from: .now, by: 1)) { clock in
                        rows(at: clock.date)
                    }
                } else {
                    rows(at: Date())
                }
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: loops.map(\.id))
    }

    private func rows(at now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(loops.enumerated()), id: \.element.id) { index, record in
                if index > 0 { Divider().opacity(0.5) }
                LoopRow(record: record, now: now)
            }
        }
    }
}

private struct LoopRow: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    let record: AgentLoopRecord
    let now: Date

    private var statusColor: Color {
        switch record.phase {
        case .running: .green
        case .syncing: .orange
        case .completed: .secondary
        case .failed: .red
        case .deliveryUnconfirmed: .orange
        }
    }

    private var statusLabel: String {
        switch record.phase {
        case .running:
            let elapsed = max(0, Int(now.timeIntervalSince(record.startedAt)))
            return lang.text("Running · %@s", lang.number(elapsed))
        case .syncing:
            return lang.text("Syncing")
        case .completed:
            return lang.text("Completed")
        case .failed:
            return lang.text("Failed")
        case .deliveryUnconfirmed:
            return lang.text("Unconfirmed")
        }
    }

    private var projectLabel: String? {
        record.projectPath.map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if record.phase == .running {
                    PulsingDot(color: .green)
                } else {
                    Circle().fill(statusColor).frame(width: 7, height: 7)
                }
                HStack(spacing: 5) {
                    AgentIcon(agent: record.direction.sourceAgent, size: 14)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    AgentIcon(agent: record.direction.targetAgent, size: 14)
                }
                Text(verbatim: "\(record.direction.sourceAgent.name) → \(record.direction.targetAgent.name)")
                    .font(.callout.weight(.medium)).lineLimit(1)
                if let projectLabel {
                    Text(verbatim: projectLabel)
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Surface.selection.opacity(0.65), in: Capsule())
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(statusLabel)
                    .font(.caption.weight(record.phase.isActive ? .medium : .regular))
                    .foregroundStyle(record.phase.isActive ? statusColor : .secondary)
                    .monospacedDigit().lineLimit(1)
            }

            if let prompt = record.promptPreview {
                Text(verbatim: prompt)
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(2)
            } else if let error = record.error {
                Text(verbatim: error)
                    .font(.caption).foregroundStyle(.red)
                    .lineLimit(2)
            }

            HStack(spacing: 10) {
                if let model = record.model {
                    Text(verbatim: model).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                }
                if !record.phase.isActive {
                    Text(lang.timestamp(record.updatedAt)).font(.caption).foregroundStyle(.tertiary)
                }
                Spacer()
                if let caller = URL(string: record.callerURI) {
                    Button { store.receive(caller) } label: {
                        Label(record.direction.sourceAgent.name, systemImage: "bubble.left")
                    }
                    .buttonStyle(.borderless).controlSize(.mini).font(.caption)
                }
                if let targetString = record.targetURI, let target = URL(string: targetString) {
                    Button { store.receive(target) } label: {
                        Label(record.direction.targetAgent.name, systemImage: "arrow.up.forward.square")
                    }
                    .buttonStyle(.borderless).controlSize(.mini).font(.caption)
                }
            }
        }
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

import ConcertinoCore
import SwiftUI

struct EnsembleProgress: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appLanguage) private var lang
    @ObservedObject var coordinator: EnsembleStore
    let run: EnsembleStore.Run

    private var status: String {
        switch coordinator.phase {
        case .designing: "Planning"
        case .confirming: "Review tasks"
        case .working: "In progress"
        case .summarizing: "Summarizing"
        case .done: "Completed"
        case .stopped: "Stopped"
        case .failed: "Check delivery"
        case .idle: "Ensemble"
        }
    }

    var body: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(lang.text(status)).font(AppTypography.sectionTitle)
                    Spacer()
                    if coordinator.phase.locked {
                        Button(lang.text(coordinator.phase == .confirming ? "Cancel" : "Stop next steps")) {
                            coordinator.stop()
                        }.buttonStyle(InlineActionStyle(appearance: .tinted))
                    }
                }
                if coordinator.phase == .confirming {
                    DisclosureGroup(lang.text("Original request")) {
                        Text(verbatim: run.request.goal).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    }
                    .foregroundStyle(.secondary)
                } else {
                    Text(verbatim: run.request.goal).foregroundStyle(.secondary).lineLimit(3)
                }
                if let plan = run.plan, !plan.steps.isEmpty {
                    if !plan.summary.isEmpty { Text(verbatim: plan.summary).textSelection(.enabled) }
                    ForEach(plan.steps) { step in
                        Divider()
                        taskRow(step)
                    }
                }
                if case .failed(let message) = coordinator.phase {
                    Text(lang.diagnostic(message)).textSelection(.enabled)
                } else if coordinator.phase == .stopped {
                    Text(lang.text("Sent tasks may still finish in the original clients.")).foregroundStyle(.secondary)
                }
                if !run.final.isEmpty {
                    if run.plan?.steps.isEmpty == false { Divider() }
                    Text(verbatim: run.final).textSelection(.enabled)
                }
                if coordinator.phase == .confirming {
                    Text(lang.text("Each client uses one conversation. Steps and results are shared as needed."))
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Spacer()
                        Button(lang.text("Confirm and run")) { coordinator.approve() }
                            .buttonStyle(InlineActionStyle(appearance: .primary, inset: 12))
                    }
                }
                if !run.sessions.isEmpty {
                    Divider()
                    HStack(spacing: 10) {
                        ForEach(Agent.allCases, id: \.self) { agent in
                            if let session = run.sessions[agent] {
                                Button {
                                    store.openInLibrary(session.id, rememberRoute: true)
                                } label: {
                                    HStack(spacing: 5) {
                                        AgentIcon(agent: agent, size: .inline)
                                        Text(verbatim: agent.name)
                                        Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .buttonStyle(InlineActionStyle())
                                .disabled(store.sessionsByID[session.id] == nil)
                                .help(session.displayTitle(in: lang))
                            }
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func taskRow(_ step: EnsembleStep) -> some View {
        let client = run.assignments[step.role]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                EnsembleGlyph(role: step.role)
                Text(lang.text(step.role.rawValue)).fontWeight(.medium)
                if run.results[step.role] != nil {
                    Image(systemName: "checkmark").foregroundStyle(.secondary)
                        .accessibilityLabel(lang.text("Completed"))
                } else if run.active.contains(step.role) {
                    ProgressView().controlSize(.mini)
                }
                Spacer()
                if run.relayed.contains(step.role) {
                    Text(lang.text("Taking over")).foregroundStyle(.secondary)
                }
                if let client {
                    AgentIcon(agent: client, size: .inline)
                    Text(verbatim: client.name)
                }
            }
            Text(verbatim: step.task).textSelection(.enabled)
            if let output = run.results[step.role] {
                DisclosureGroup(lang.text("Result")) { Text(verbatim: output).textSelection(.enabled) }
            } else if !step.after.isEmpty {
                let names = step.after.map { lang.text($0.rawValue) }.joined(separator: " · ")
                Text(lang.text("After %@", names)).font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

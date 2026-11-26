import SwiftUI
import ConcertinoCore

struct ProfileView: View {
    let agent: Agent
    @EnvironmentObject private var store: AppStore
    @State private var recording = false

    var body: some View {
        ScrollView {
            if let profile = store.library.profiles[agent] {
                let now = store.library.refreshed
                let sessions = store.library.sessions.filter { $0.agent == agent && !$0.isChild }
                let projects = store.library.projects.filter { $0.agents.contains(agent) }
                let active = Set(projects.flatMap { $0.sessions.map(\.id) })
                let recent = sessions.filter { active.contains($0.id) }
                VStack(alignment: .leading, spacing: 25) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(agent.name).font(.system(size: 29, weight: .semibold))
                        Text("\(profile.sessions) sessions  ·  \(projects.count) current projects")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    if !profile.available {
                        Label("No local session index is available for this agent.", systemImage: "tray")
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 24) {
                        metric(profile, label: "Today", since: Calendar.current.startOfDay(for: now),
                               through: now, includingStart: true)
                        Rectangle().fill(Surface.rule).frame(width: 1, height: 45)
                        metric(profile, label: "Last 7 Days", since: now.addingTimeInterval(-7 * 86_400), through: now)
                    }.padding(.vertical, 5)
                    Divider()
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Usage windows").font(.headline)
                            Spacer()
                            if agent == .antigravity {
                                Button("Record usage…") { recording = true }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        let quotas = store.readings(for: agent)
                        if quotas.isEmpty {
                            ForEach(["5-hour", "Weekly"], id: \.self) { window in
                                HStack {
                                    Text(window)
                                    Spacer()
                                    Text("–").foregroundStyle(.secondary)
                                }.font(.callout)
                            }
                        } else {
                            ForEach(quotas, id: \.self) { quota in
                                QuotaRow(quota: quota, tint: store.profileColor(for: agent), now: now)
                            }
                        }
                    }
                    Divider()
                    TokenActivityGrid(activity: store.activity[agent] ?? TokenActivity(asOf: now), tint: store.profileColor(for: agent))
                        .task(id: now) { store.loadActivity(for: agent) }
                    if !recent.isEmpty {
                        VStack(alignment: .leading, spacing: 7) {
                            Text("Recent sessions").font(.headline)
                            ForEach(recent.prefix(4)) { session in
                                Button { store.show(session) } label: {
                                    SessionRow(session: session, showAgent: false)
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                    if !profile.issues.isEmpty || profile.unattributed > 0 {
                        DisclosureGroup("Some usage records are incomplete") {
                            VStack(alignment: .leading) {
                                ForEach(profile.issues, id: \.self) { Text($0) }
                                if profile.unattributed > 0 { Text("\(profile.unattributed.formatted(.number.locale(Interface.locale))) tokens have no timestamp.") }
                            }.font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxWidth: 650, alignment: .leading)
                .padding(.horizontal, 36).padding(.top, 20).padding(.bottom, 32).frame(maxWidth: .infinity)
            }
        }
        .sheet(isPresented: $recording) { QuotaForm { store.record($0) } }
    }

    private func metric(_ profile: Profile, label: String, since start: Date, through now: Date,
                        includingStart: Bool = false) -> some View {
        let tokens = profile.tokens(since: start, through: now, includingStart: includingStart)
        let unknown = !profile.available || (tokens == 0 && (!profile.issues.isEmpty || profile.unattributed > 0))
        return VStack(alignment: .leading, spacing: 9) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(unknown ? "—" : tokens.formatted(.number.notation(.compactName).locale(Interface.locale)))
                    .font(.system(size: 32, weight: .medium)).monospacedDigit()
                Text("tokens").font(.callout).foregroundStyle(.secondary)
            }
            if unknown { Text("Unavailable").font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(unknown ? "No local records for this window" : "\(tokens.formatted(.number.locale(Interface.locale))) tokens · \(Interface.timestamp(start)) – \(Interface.timestamp(now))")
        .accessibilityElement(children: .ignore).accessibilityLabel("\(label) usage")
        .accessibilityValue(unknown ? "Unavailable" : "\(tokens) tokens")
    }
}

private struct QuotaRow: View {
    let quota: Quota
    let tint: Color
    let now: Date
    var body: some View {
        let expired = quota.hasEnded(at: now)
        let window = quota.minutes == 10080 ? "Weekly" : quota.minutes == 300 ? "5-hour" : "\(quota.minutes) minutes"
        let used = quota.usedPercent.formatted(.number.precision(.fractionLength(0...1)).locale(Interface.locale))
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(quota.displayGroup.isEmpty ? window : "\(quota.displayGroup) · \(window)").font(.callout.weight(.medium))
                Spacer()
                Text("\(expired ? "Previous window" : "Used") \(used)%").font(.callout).monospacedDigit()
            }
            ProgressView(value: quota.usedPercent, total: 100)
                .progressViewStyle(.linear).tint(expired ? .secondary : tint)
            HStack {
                Text("\(quota.source) · \(Interface.timestamp(quota.observed))")
                Spacer()
                if let reset = quota.resets {
                    Text("\(expired ? "Window ended" : "Resets") \(Interface.timestamp(reset))")
                }
            }.font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct QuotaForm: View {
    let save: (Quota) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var group = "Gemini"
    @State private var minutes = 300
    @State private var percent = ""
    @State private var hasReset = false
    @State private var reset = Date()
    private var value: Double? { Double(percent.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Record Antigravity usage").font(.title2.weight(.semibold))
            Form {
                TextField("Model group", text: $group)
                Picker("Usage window", selection: $minutes) { Text("5-hour").tag(300); Text("Weekly").tag(10080) }
                TextField("Percent used", text: $percent, prompt: Text("0–100"))
                Toggle("Include reset time", isOn: $hasReset)
                if hasReset { DatePicker("Resets at", selection: $reset) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    guard let value, (0...100).contains(value) else { return }
                    save(Quota(minutes: minutes, usedPercent: value, resets: hasReset ? reset : nil,
                               observed: Date(), group: group.trimmingCharacters(in: .whitespacesAndNewlines), source: "Manual"))
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(value.map { !(0...100).contains($0) } ?? true)
            }
        }.padding(24).frame(width: 380)
    }
}

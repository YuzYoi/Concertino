import SwiftUI
import ConcertinoCore

struct ProfileTokenAmount: View {
    let amount: String
    let unit: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: amount).font(.system(size: 32, weight: .medium)).monospacedDigit()
                .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.65)
            Text(verbatim: unit).font(.callout).foregroundStyle(.secondary)
                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
        }
    }
}

struct ProfileView: View {
    @Environment(\.appLanguage) private var lang
    let agent: Agent
    @EnvironmentObject private var store: AppStore
    @State private var recording = false

    var body: some View {
        DetailScrollView {
            if let profile = store.library.profiles[agent] {
                let now = store.library.refreshed
                let sessions = store.library.sessions.filter { $0.agent == agent && !$0.isChild }
                let projects = store.library.projects.filter { $0.agents.contains(agent) }
                let active = Set(projects.flatMap { $0.sessions.map(\.id) })
                let recent = sessions.filter { active.contains($0.id) }
                VStack(alignment: .leading, spacing: 25) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(agent.name).font(.system(size: 29, weight: .semibold))
                        Text(lang.text("%@ sessions  ·  %@ current projects", lang.number(profile.sessions), lang.number(projects.count)))
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    if !profile.available {
                        Label(lang.text("No local session index is available for this agent."), systemImage: "tray")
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
                            Text(lang.text("Usage windows")).font(.headline)
                            Spacer()
                            if agent == .antigravity {
                                Button(lang.text("Record usage…")) { recording = true }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        let quotas = store.readings(for: agent)
                        if quotas.isEmpty {
                            ForEach(["5-hour", "Weekly"], id: \.self) { window in
                                HStack {
                                    Text(lang.text(window))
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
                            Text(lang.text("Recent sessions")).font(.headline)
                            ForEach(recent.prefix(4)) { session in
                                Button { store.show(session) } label: {
                                    SessionRow(session: session, showAgent: false)
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                    if !profile.issues.isEmpty || profile.unattributed > 0 {
                        DisclosureGroup(lang.text("Some usage records are incomplete")) {
                            VStack(alignment: .leading) {
                                ForEach(profile.issues, id: \.self) { Text(lang.diagnostic($0)) }
                                if profile.unattributed > 0 { Text(lang.text("%@ tokens have no timestamp.", lang.number(profile.unattributed))) }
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
            Text(lang.text(label)).font(.callout).foregroundStyle(.secondary)
            ProfileTokenAmount(amount: unknown ? "—" : tokens.formatted(.number.notation(.compactName).locale(lang.locale)),
                               unit: lang.text("tokens"))
            if unknown { Text(lang.text("Unavailable")).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(unknown ? lang.text("No local records for this window") : "\(lang.tokens(tokens)) · \(lang.timestamp(start)) – \(lang.timestamp(now))")
        .accessibilityElement(children: .ignore).accessibilityLabel(lang.text("%@ usage", lang.text(label)))
        .accessibilityValue(unknown ? lang.text("Unavailable") : lang.tokens(tokens))
    }
}

private struct QuotaRow: View {
    @Environment(\.appLanguage) private var lang
    let quota: Quota
    let tint: Color
    let now: Date
    var body: some View {
        let expired = quota.hasEnded(at: now)
        let window = quota.minutes == 10080 ? lang.text("Weekly") : quota.minutes == 300 ? lang.text("5-hour") : lang.text("%@ minutes", lang.number(quota.minutes))
        let used = lang.percent(quota.usedPercent)
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(quota.displayGroup.isEmpty ? window : "\(quota.displayGroup) · \(window)").font(.callout.weight(.medium))
                Spacer()
                Text(lang.text(expired ? "Previous window %@" : "Used %@", used)).font(.callout).monospacedDigit()
            }
            ProgressView(value: quota.usedPercent, total: 100)
                .progressViewStyle(.linear).tint(expired ? .secondary : tint)
            HStack {
                Text("\(quota.source == "Manual" ? lang.text("Manual") : quota.source) · \(lang.timestamp(quota.observed))")
                Spacer()
                if let reset = quota.resets {
                    Text(lang.text(expired ? "Window ended %@" : "Resets %@", lang.timestamp(reset)))
                }
            }.font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct QuotaForm: View {
    @Environment(\.appLanguage) private var lang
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
            Text(lang.text("Record Antigravity usage")).font(.title2.weight(.semibold))
            Form {
                TextField(lang.text("Model group"), text: $group)
                Picker(lang.text("Usage window"), selection: $minutes) { Text(lang.text("5-hour")).tag(300); Text(lang.text("Weekly")).tag(10080) }
                TextField(lang.text("Percent used"), text: $percent, prompt: Text("0–100"))
                Toggle(lang.text("Include reset time"), isOn: $hasReset)
                if hasReset { DatePicker(lang.text("Resets at"), selection: $reset) }
            }
            HStack {
                Spacer()
                Button(lang.text("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(lang.text("Save")) {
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

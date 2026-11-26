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
                        metric(profile, hours: 5, label: "Last 5 hours", now: now)
                        Rectangle().fill(Surface.rule).frame(width: 1, height: 45)
                        metric(profile, hours: 168, label: "Last 7 days", now: now)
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
                            Text(agent == .antigravity ? "No provider reading yet. You can record the limits shown in Antigravity." : "No provider limits were reported in recent sessions.")
                                .font(.callout).foregroundStyle(.secondary)
                        } else {
                            ForEach(quotas, id: \.self) { quota in
                                QuotaRow(quota: quota, tint: agent.tint, now: now)
                            }
                        }
                    }
                    Divider()
                    ActivityGrid(sessions: sessions, tint: agent.tint, now: now)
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

    private func metric(_ profile: Profile, hours: Int, label: String, now: Date) -> some View {
        let start = now.addingTimeInterval(Double(-hours * 3600))
        let tokens = profile.tokens(since: start, through: now)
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
        let expired = quota.resets.map { $0 <= now } ?? false
        let window = quota.minutes == 10080 ? "Weekly" : quota.minutes == 300 ? "5-hour" : "\(quota.minutes) minutes"
        let used = quota.usedPercent.formatted(.number.precision(.fractionLength(0...1)).locale(Interface.locale))
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(quota.group.isEmpty ? window : "\(quota.group) · \(window)").font(.callout.weight(.medium))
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

private struct ActivityGrid: View {
    let tint: Color
    let now: Date
    private let calendar: Calendar
    private let dates: [Date]
    private let counts: [Date: Int]
    private let weeks = 26

    init(sessions: [Session], tint: Color, now: Date) {
        self.tint = tint
        self.now = now
        let cal = Calendar.current
        calendar = cal
        let today = cal.startOfDay(for: now)
        let daysSinceMonday = (cal.component(.weekday, from: today) + 5) % 7
        let first = cal.date(byAdding: .day, value: -(25 * 7 + daysSinceMonday), to: today)!
        dates = (0..<(26 * 7)).map { cal.date(byAdding: .day, value: $0, to: first)! }
        counts = sessions.compactMap(\.created).filter { $0 >= first && $0 <= now }
            .reduce(into: [:]) { $0[cal.startOfDay(for: $1), default: 0] += 1 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Session activity").font(.headline)
                Spacer()
                Text("\(counts.values.reduce(0, +)) new sessions in 26 weeks").font(.caption).foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                let width = max(6, (geometry.size.width - 18 - CGFloat(weeks - 1) * 3) / CGFloat(weeks))
                let size: CGFloat = 10
                HStack(alignment: .top, spacing: 3) {
                    VStack(spacing: 3) {
                        ForEach(0..<7) { day in
                            Text(["M", "", "W", "", "F", "", "S"][day]).font(.system(size: 8))
                                .frame(width: 15, height: size)
                        }
                    }.foregroundStyle(.tertiary)
                    ForEach(0..<weeks, id: \.self) { week in
                        VStack(spacing: 3) {
                            ForEach(0..<7) { day in
                                let date = dates[week * 7 + day], count = counts[date, default: 0]
                                let future = date > calendar.startOfDay(for: now)
                                let base = Color(nsColor: .quaternaryLabelColor).opacity(0.44)
                                RoundedRectangle(cornerRadius: 2.2)
                                    .fill(future ? .clear : count == 0 ? base : tint.opacity(min(1, 0.25 + 0.19 * Double(count))))
                                    .frame(width: width, height: size)
                                    .help(future ? "" : "\(date.formatted(.dateTime.year().month().day().locale(Interface.locale))) · \(count) new sessions")
                            }
                        }
                    }
                }
            }.frame(height: 88)
            HStack {
                Text(dates[0].formatted(.dateTime.month().day().locale(Interface.locale)))
                Spacer()
                Text(now.formatted(.dateTime.month().day().locale(Interface.locale)))
            }.font(.caption2).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Session activity over 26 weeks")
        .accessibilityValue("\(counts.values.reduce(0, +)) new sessions")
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

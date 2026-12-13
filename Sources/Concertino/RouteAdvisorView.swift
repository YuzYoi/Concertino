import SwiftUI
import ConcertinoCore

struct RouteAdvisorView: View {
    @Environment(\.appLanguage) private var lang
    @Bindable var advisor: RouteAdvisor
    let preferences: VPNPreferences
    @ViewState private var pending: Consent?

    private struct Consent {
        let group: RouteSelector
        let candidate: String
        let target: RouteTarget
        let measuredAt: Date?
    }

    private var result: RouteComparison? { advisor.verification ?? advisor.comparison }
    private var applying: Bool { advisor.phase == .applying || advisor.phase == .undoing }
    private var service: Binding<String> {
        Binding(get: { advisor.target.rawValue }, set: { if let site = RouteTarget(rawValue: $0) { advisor.target = site } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let group = advisor.group {
                samples(group)
                Hairline()
                footer(group)
            } else if !advisor.busy, advisor.message == nil {
                caption("Compare two nodes in a manual Mihomo group. Comparing alone keeps the current route.")
            }
            if let message = advisor.message { caption(message) }
            if let change = advisor.undo {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.uturn.backward").foregroundStyle(.secondary)
                    Text(verbatim: lang.text("Restore %@ in %@", change.group.selected, change.group.name))
                        .font(.callout).lineLimit(2).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Button(lang.text("Undo")) { advisor.restore() }
                        .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12)).disabled(advisor.busy)
                }
            }
        }
        .confirmationDialog(lang.text("Change this proxy group?"), isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { value in
            Button(lang.text(value.measuredAt == nil ? "Compare and switch if faster" : "Switch and verify")) {
                guard value.group == advisor.group, value.candidate == advisor.candidate, value.target == advisor.target else { return }
                if let measured = value.measuredAt {
                    if measured == advisor.comparison?.measuredAt { advisor.applyConfirmed() }
                } else {
                    advisor.compare(applyIfFaster: true)
                }
            }
            Button(lang.text("Cancel"), role: .cancel) {}
        } message: { value in
            Text(verbatim: "\(value.group.name)\n\(value.group.selected) → \(value.candidate)\n\n" +
                 lang.text("This affects every app using the group. For this run only, switch if all three tests to %@ are faster and the median improves by at least 20%% and 50 ms. Retest and try to restore if the gain disappears.", value.target.rawValue))
        }
        .onDisappear { pending = nil }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.branch").foregroundStyle(AppPalette.iris)
            Text(lang.text("Compare routes")).font(AppTypography.sectionTitle).fixedSize()
            Spacer(minLength: 0)
            if advisor.group != nil {
                selection("Policy group", $advisor.groupName, advisor.groups.map(\.name), symbol: "square.stack")
                selection("Test site", service, RouteTarget.allCases.map(\.rawValue), symbol: "globe")
                    .fixedSize()
            }
            if advisor.phase == .loading {
                ProgressView().controlSize(.small)
                cancel
            } else if advisor.group == nil && !advisor.busy {
                Button(lang.text("Load routes")) { advisor.load(preferences) }
                    .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
            } else {
                HeaderIconButton { advisor.load(preferences) } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(advisor.busy)
                    .help(lang.text("Reload")).accessibilityLabel(lang.text("Reload"))
            }
        }
    }

    private var cancel: some View {
        Button(lang.text("Cancel")) { advisor.cancelRead() }.buttonStyle(InlineActionStyle())
    }

    private func selection(_ key: String, _ binding: Binding<String>, _ options: [String], symbol: String? = nil) -> some View {
        Menu {
            Picker(lang.text(key), selection: binding) {
                ForEach(options, id: \.self) { name in Text(verbatim: name).tag(name) }
            }.pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 6) {
                if let symbol {
                    if symbol == "globe", let logo = SiteIcons.images[advisor.target.rawValue.lowercased()] {
                        Image(nsImage: logo).resizable().scaledToFit().frame(width: 14, height: 14)
                    } else {
                        Image(systemName: symbol).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Text(verbatim: binding.wrappedValue).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, symbol == nil ? 0 : 10)
            .frame(minHeight: 26)
            .background(symbol == nil ? .clear : Surface.innerTile, in: Capsule())
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .disabled(advisor.busy)
        .accessibilityLabel(lang.text(key)).accessibilityValue(binding.wrappedValue)
        .help(lang.text(key) + " · " + binding.wrappedValue)
    }

    /// Keep the names, measurements and roles on the same line. In a successful
    /// retest the candidate is now the selected route, so also swap the readings.
    private func samples(_ group: RouteSelector) -> some View {
        let swapped = advisor.verification != nil
        let maximum = result?.rounds.flatMap { [$0.current, $0.candidate] }.compactMap { $0 }.max() ?? 1
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
            if result != nil {
                GridRow {
                    Text(lang.text("Route")).gridCellColumns(2)
                    ForEach(1...3, id: \.self) { n in
                        Text(lang.text("Run %@", String(n))).frame(width: 48, alignment: .trailing)
                    }
                    Text(lang.text("Median")).frame(width: 74, alignment: .trailing)
                }.font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach([true, false], id: \.self) { selected in
                GridRow {
                    Text(lang.text(selected ? "Current" : "Alternative")).font(.callout).foregroundStyle(.secondary)
                        .fixedSize()
                    HStack(spacing: 0) {
                        if selected {
                            Text(verbatim: group.selected).lineLimit(1).truncationMode(.middle).help(group.selected)
                        } else {
                            selection("Compare with", $advisor.candidate, advisor.choices)
                        }
                        Spacer(minLength: 0)
                    }.frame(maxWidth: .infinity, minHeight: 27, alignment: .leading)
                    if let result {
                        let original = selected != swapped
                        ForEach(result.rounds.indices, id: \.self) { n in
                            let pair = result.rounds[n]
                            sample(original ? pair.current : pair.candidate, maximum, original ? .secondary : AppPalette.cobalt)
                        }
                        let median = original ? result.currentMedian : result.candidateMedian
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(verbatim: median.map(String.init) ?? "—")
                                .font(AppTypography.total(18)).monospacedDigit()
                            if median != nil { Text("ms").font(.callout).foregroundStyle(.secondary) }
                        }.frame(width: 74, alignment: .trailing)
                    }
                }
            }
        }
    }

    private func sample(_ value: Int?, _ maximum: Int, _ color: Color) -> some View {
        VStack(alignment: .trailing, spacing: 5) {
            Text(verbatim: value.map(String.init) ?? "—").font(.callout).monospacedDigit()
            GeometryReader { geo in
                Capsule().fill(Color.secondary.opacity(0.11))
                if let value {
                    Capsule().fill(color).frame(width: geo.size.width * CGFloat(value) / CGFloat(max(1, maximum)))
                }
            }.frame(height: 3)
        }
        .frame(width: 48)
        .accessibilityLabel(value.map { "\($0) ms" } ?? lang.text("Failed"))
    }

    @ViewBuilder private func footer(_ group: RouteSelector) -> some View {
        if advisor.busy {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                if applying {
                    caption(advisor.phase == .undoing ? "Restoring…" : "Switching and verifying…")
                } else {
                    Text("\(advisor.round)/3").monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    cancel
                }
            }.frame(minHeight: 30)
        } else if let result {
            TimelineView(.periodic(from: result.measuredAt, by: 5)) { time in
                let trial = advisor.comparison?.outcome == .trial
                let expired = trial && !result.isFresh(at: time.date)
                HStack(spacing: 8) {
                    if expired { caption("Comparison expired. Compare again before switching.") }
                    else { conclusion(result) }
                    Spacer(minLength: 4)
                    Button(lang.text("Compare again")) { advisor.compare(applyIfFaster: false) }
                        .buttonStyle(InlineActionStyle()).fixedSize()
                    if trial && !expired {
                        Button(lang.text("Switch and verify…")) {
                            pending = Consent(group: result.group, candidate: result.candidate,
                                              target: result.target, measuredAt: result.measuredAt)
                        }.buttonStyle(InlineActionStyle(appearance: .primary, inset: 14)).fixedSize()
                    }
                }
            }
        } else {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(lang.text("Switch if faster…")) {
                    pending = Consent(group: group, candidate: advisor.candidate, target: advisor.target, measuredAt: nil)
                }.buttonStyle(InlineActionStyle())
                Button(lang.text("Compare")) { advisor.compare(applyIfFaster: false) }
                    .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 14))
            }.disabled(advisor.candidate.isEmpty)
        }
    }

    @ViewBuilder private func conclusion(_ result: RouteComparison) -> some View {
        switch result.outcome {
        case .trial:
            if let before = result.currentMedian, let after = result.candidateMedian {
                let percent = lang.percent(100 * Double(before - after) / Double(before))
                Image(systemName: advisor.verification == nil ? "arrow.down.right" : "checkmark.circle")
                    .foregroundStyle(AppPalette.emerald)
                let title = advisor.verification == nil ? "%@ ms faster · %@" : "Verified · %@ ms faster · %@"
                Text(lang.text(title, String(before - after), percent)).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .keep: caption("Keep the current route")
        case .similar: caption("No consistent gain")
        case .incomplete: caption("Missing samples. Retest before switching.")
        }
    }

    private func caption(_ key: String) -> some View {
        Text(lang.text(key)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

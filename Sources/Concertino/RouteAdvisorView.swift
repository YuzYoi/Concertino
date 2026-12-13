import SwiftUI
import ConcertinoCore

struct RouteAdvisorView: View {
    @Environment(\.appLanguage) private var lang
    @Bindable var advisor: RouteAdvisor
    let preferences: VPNPreferences
    @ViewState private var pending: Consent?
    @ViewState private var switchOnce = false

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
                caption("Test latency and stalls on two sites.")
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
        .confirmationDialog(lang.text(pending?.measuredAt == nil ? "Switch automatically this time?" : "Switch route?"), isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { value in
            Button(lang.text(value.measuredAt == nil ? "Start test" : "Switch and verify")) {
                guard value.group == advisor.group, value.candidate == advisor.candidate, value.target == advisor.target else { return }
                if let measured = value.measuredAt {
                    if measured == advisor.comparison?.measuredAt { advisor.applyConfirmed() }
                } else {
                    switchOnce = false
                    advisor.compare(applyIfFaster: true)
                }
            }
            Button(lang.text("Cancel"), role: .cancel) {}
        } message: { value in
            let rule = value.measuredAt == nil
                ? lang.text("Switch only if %@ is consistently faster and %@ stays stable.",
                            value.target.rawValue, value.target.reference.rawValue) + "\n"
                : ""
            Text(verbatim: "\(value.group.selected) → \(value.candidate)\n\n" + rule +
                 lang.text("All apps in %@ will switch. If the gain disappears, Concertino will try to switch back.", value.group.name))
        }
        .onChange(of: advisor.group) { _, _ in resetConsent() }
        .onChange(of: advisor.target) { _, _ in resetConsent() }
        .onChange(of: advisor.candidate) { _, _ in resetConsent() }
        .onDisappear { resetConsent() }
    }

    private func resetConsent() {
        pending = nil
        switchOnce = false
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(lang.text("Route diagnostics")).font(AppTypography.sectionTitle).fixedSize()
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
                HeaderIconButton { resetConsent(); advisor.load(preferences) } label: { Image(systemName: "arrow.clockwise") }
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
                if key == "Compare with", options.count > 1 {
                    Text(lang.text("Screen %@ routes", String(advisor.group?.shortlist.count ?? 0))).tag("")
                }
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
                Text(verbatim: binding.wrappedValue.isEmpty ? lang.text("Screen %@ routes", String(advisor.group?.shortlist.count ?? 0)) : binding.wrappedValue).lineLimit(1).truncationMode(.middle)
                if symbol != nil { Spacer(minLength: 0) }
                Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, symbol == nil ? 0 : 10)
            .frame(width: symbol == nil ? nil : symbol == "globe" ? 128 : 138, height: 26)
            .background(symbol == nil ? .clear : Surface.innerTile, in: Capsule())
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .disabled(advisor.busy)
        .accessibilityLabel(lang.text(key)).accessibilityValue(binding.wrappedValue.isEmpty ? lang.text("Screen %@ routes", String(advisor.group?.shortlist.count ?? 0)) : binding.wrappedValue)
        .help(lang.text(key) + " · " + binding.wrappedValue)
    }

    private func samples(_ group: RouteSelector) -> some View {
        let swapped = advisor.verification != nil
        return Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 7) {
            if let result {
                GridRow {
                    Text(lang.text("Median")).gridCellColumns(2)
                    heading(result.target, count: result.rounds.count)
                    heading(result.target.reference, count: result.referenceRounds.count)
                }.font(.callout).foregroundStyle(.secondary)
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
                    }.frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    if let result {
                        series(result.primary, current: selected, reversed: swapped)
                        series(result.reference, current: selected, reversed: swapped)
                    }
                }
            }
        }
    }

    private func heading(_ target: RouteTarget, count: Int) -> some View {
        Text(verbatim: target.rawValue + " · " + lang.text("%@ checks", String(count)))
            .frame(maxWidth: .infinity, alignment: .trailing)
            .lineLimit(1).gridCellUnsizedAxes(.horizontal)
    }

    private func series(_ pair: RouteComparison.Comparison, current: Bool, reversed: Bool) -> some View {
        let maximum = max(pair.current.sorted.last ?? 1, pair.candidate.sorted.last ?? 1)
        let data = current != reversed ? pair.current : pair.candidate
        let color: Color = current ? .secondary : AppPalette.cobalt
        let values = data.samples.map { $0.map(String.init) ?? "×" }.joined(separator: " · ")
        let label = data.median.map { "\($0) ms" } ?? "—"
        return HStack(spacing: 5) {
            Canvas { context, size in
                let step = (size.width - 5) / CGFloat(max(1, data.samples.count - 1))
                var path = Path(), points = Path(), broken = true
                for (index, value) in data.samples.enumerated() {
                    let x = 2.5 + CGFloat(index) * step
                    guard let value else {
                        context.fill(Path(ellipseIn: CGRect(x: x - 2, y: size.height - 4, width: 4, height: 4)), with: .color(.orange))
                        broken = true
                        continue
                    }
                    let y = size.height - 2.5 - (size.height - 5) * CGFloat(value) / CGFloat(maximum)
                    let point = CGPoint(x: x, y: y)
                    if broken { path.move(to: point) } else { path.addLine(to: point) }
                    points.addEllipse(in: CGRect(x: x - 1.8, y: y - 1.8, width: 3.6, height: 3.6))
                    broken = false
                }
                context.stroke(path, with: .color(color.opacity(0.65)), lineWidth: 1.2)
                context.fill(points, with: .color(color))
            }.frame(minWidth: 44, idealWidth: 68, maxWidth: 98, minHeight: 24, maxHeight: 24)
            Text(verbatim: label).monospacedDigit().foregroundStyle(data.failures > 0 ? AppPalette.amber : Color.primary)
                .frame(width: 62, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(label + " · " + values)
        .help(values + " ms")
    }

    @ViewBuilder private func footer(_ group: RouteSelector) -> some View {
        if advisor.busy {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                if applying {
                    caption(advisor.phase == .undoing ? "Restoring…" : "Switching and verifying…")
                } else {
                    if advisor.phase == .screening {
                        caption("Screening routes…")
                    } else {
                        Text(verbatim: "\(advisor.round)/\(RouteComparison.pairCount)").monospacedDigit().foregroundStyle(.secondary)
                    }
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
            HStack(spacing: 12) {
                if advisor.candidate.isEmpty {
                    caption("Find a faster route without switching.")
                } else {
                    Toggle(lang.text("Auto-switch if faster this time"), isOn: $switchOnce)
                        .toggleStyle(.checkbox).font(.callout)
                }
                Spacer(minLength: 0)
                Button(lang.text(switchOnce ? "Test and auto-switch…" : "Run diagnostics")) {
                    if switchOnce && !advisor.candidate.isEmpty {
                        pending = Consent(group: group, candidate: advisor.candidate, target: advisor.target, measuredAt: nil)
                    } else {
                        advisor.compare(applyIfFaster: false)
                    }
                }.buttonStyle(InlineActionStyle(appearance: .tinted, inset: 14)).fixedSize()
            }.disabled(advisor.choices.isEmpty)
        }
    }

    @ViewBuilder private func conclusion(_ result: RouteComparison) -> some View {
        switch result.outcome {
        case .trial:
            if let before = result.currentMedian, let after = result.candidateMedian {
                let wins = "\(result.primary.wins)/\(result.rounds.count)"
                Image(systemName: advisor.verification == nil ? "arrow.down.right" : "checkmark.circle")
                    .foregroundStyle(AppPalette.emerald)
                let title = advisor.verification == nil ? "%@ ms faster · %@ wins" : "Verified · %@ ms faster · %@ wins"
                Text(lang.text(title, String(before - after), wins)).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .referenceSlower:
            Text(lang.text("Keep this route. %@ slowed down.", result.target.reference.rawValue))
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        case .unreachable: caption("Neither route reached one of the sites.")
        case .variable: caption("Inconsistent gains or a stall. Keep this route.")
        case .keep: caption("Keep the current route")
        case .similar: caption("No consistent gain")
        case .incomplete: caption("Missing samples. Retest before switching.")
        }
    }

    private func caption(_ key: String) -> some View {
        Text(lang.text(key)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

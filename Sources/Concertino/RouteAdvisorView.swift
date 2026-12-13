import SwiftUI
import ConcertinoCore

struct RouteAdvisorView: View {
    @Environment(\.appLanguage) private var lang
    @Bindable var advisor: RouteAdvisor
    let preferences: VPNPreferences
    @ViewState private var pending: RouteComparison?

    private var result: RouteComparison? { advisor.verification ?? advisor.comparison }
    private var service: Binding<String> {
        Binding(get: { advisor.target.rawValue }, set: { if let site = RouteTarget(rawValue: $0) { advisor.target = site } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let group = advisor.group {
                samples(group)
                Hairline()
                controls(group)
            }
            if advisor.busy || advisor.message != nil || result != nil || advisor.nextCheck != nil {
                status
            }
            if let change = advisor.undo {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.uturn.backward").foregroundStyle(.secondary)
                    Text(verbatim: lang.text("Restore %@ in %@", change.group.selected, change.group.name))
                        .font(.callout).lineLimit(2).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Button(lang.text(advisor.automatic ? "Stop and undo" : "Undo")) { advisor.restore() }
                        .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12)).disabled(advisor.busy)
                }
            }
        }
        .confirmationDialog(lang.text("Switch route?"), isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { value in
            Button(lang.text("Switch and verify")) {
                guard value.group == advisor.group, value.target == advisor.target,
                      value.candidate == advisor.comparison?.candidate,
                      value.measuredAt == advisor.comparison?.measuredAt else { return }
                advisor.applyConfirmed()
            }
            Button(lang.text("Cancel"), role: .cancel) {}
        } message: { value in
            Text(verbatim: "\(value.group.selected) → \(value.candidate)\n\n" +
                 lang.text("All apps in %@ will switch. If the gain disappears, Concertino will try to switch back.", value.group.name))
        }
        .onDisappear { pending = nil }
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
            HeaderIconButton { advisor.load(preferences) } label: { Image(systemName: "arrow.clockwise") }
                .disabled(advisor.busy)
                .keyboardShortcut("r")
                .help(lang.text("Reload routes")).accessibilityLabel(lang.text("Reload routes"))
        }
    }

    private func controls(_ group: RouteSelector) -> some View {
        HStack(spacing: 9) {
            Toggle(isOn: Binding(get: { advisor.automatic }, set: { enabled in
                if enabled { advisor.startAutomatic() } else { advisor.stopAutomatic() }
            })) {
                Text(lang.text("Auto-switch to a faster route"))
            }
            .toggleStyle(.switch).controlSize(.small).labelsHidden()
            .disabled(!advisor.automatic && (advisor.busy || advisor.choices.isEmpty))
            .help(lang.text("Checks every 5 minutes for all apps in %@. Stops on quit.", group.name))
            Text(lang.text("Auto-switch to a faster route")).fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            Button(lang.text("Run diagnostics")) { advisor.compare() }
                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 14)).fixedSize()
                .disabled(advisor.busy || advisor.awaitingConfirmation || advisor.choices.isEmpty)
                .help(lang.text(advisor.awaitingConfirmation ? "Waiting for the second check" : "Run diagnostics"))
        }
    }

    private func selection(_ key: String, _ binding: Binding<String>, _ options: [String], symbol: String? = nil) -> some View {
        let automatic = lang.text("Screen %@ routes", String(advisor.group?.shortlist.count ?? 0))
        let display = binding.wrappedValue.isEmpty ? alternative ?? automatic : binding.wrappedValue
        let locked = advisor.busy || advisor.automatic || options.count <= 1
        let label = HStack(spacing: 6) {
            if let symbol {
                if symbol == "globe", let logo = SiteIcons.images[advisor.target.rawValue.lowercased()] {
                    Image(nsImage: logo).resizable().scaledToFit().frame(width: 14, height: 14)
                } else {
                    Image(systemName: symbol).font(.callout).foregroundStyle(.secondary)
                }
            }
            Text(verbatim: display).lineLimit(1).truncationMode(.middle)
            if symbol != nil { Spacer(minLength: 0) }
            if options.count > 1 {
                Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
                    .opacity(locked ? 0 : 1)
            }
        }
        .padding(.horizontal, symbol == nil ? 0 : 10)
        .frame(minWidth: symbol == nil ? nil : symbol == "globe" ? 128 : 108,
               maxWidth: symbol == nil ? nil : symbol == "globe" ? 128 : 180,
               minHeight: 26, maxHeight: 26)
        .background(symbol == nil ? .clear : Surface.innerTile, in: Capsule())
        .contentShape(Rectangle())
        return Group {
            if locked {
                label.accessibilityElement(children: .ignore)
            } else {
                Menu {
                    Picker(lang.text(key), selection: binding) {
                        if key == "Compare with", options.count > 1 { Text(automatic).tag("") }
                        ForEach(options, id: \.self) { name in Text(verbatim: name).tag(name) }
                    }.pickerStyle(.inline).labelsHidden()
                } label: { label }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            }
        }
        .accessibilityLabel(lang.text(key)).accessibilityValue(display)
        .help(lang.text(key) + " · " + display)
    }

    private var alternative: String? { advisor.verification?.group.selected ?? advisor.comparison?.candidate }

    private func samples(_ group: RouteSelector) -> some View {
        let swapped = advisor.verification != nil
        return Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            GridRow {
                Text(lang.text("Median")).gridCellColumns(2)
                heading(advisor.target, count: result?.rounds.count)
                heading(advisor.target.reference, count: result?.referenceRounds.count)
            }.font(.callout).foregroundStyle(.secondary)
            ForEach([true, false], id: \.self) { selected in
                GridRow {
                    Text(lang.text(selected ? "Current" : "Alternative")).font(.callout).foregroundStyle(.secondary)
                        .fixedSize()
                    HStack(spacing: 0) {
                        if selected {
                            Text(verbatim: group.selected).lineLimit(1).truncationMode(.middle).help(group.selected)
                        } else if advisor.automatic || advisor.choices.count == 1 {
                            let route = alternative ?? (advisor.candidate.isEmpty ? nil : advisor.candidate)
                            Text(verbatim: route ?? lang.text("Screen %@ routes", String(group.shortlist.count)))
                                .lineLimit(1).truncationMode(.middle).help(route ?? "")
                        } else {
                            selection("Compare with", $advisor.candidate, advisor.choices)
                        }
                        Spacer(minLength: 0)
                    }.frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    reading(result?.primary, current: selected, reversed: swapped)
                    reading(result?.reference, current: selected, reversed: swapped)
                }
            }
        }
    }

    private func heading(_ target: RouteTarget, count: Int?) -> some View {
        Text(verbatim: target.rawValue)
            .frame(maxWidth: .infinity, alignment: .center)
            .lineLimit(1).gridCellUnsizedAxes(.horizontal)
            .help(count.map { lang.text("%@ checks", String($0)) } ?? target.rawValue)
    }

    @ViewBuilder private func reading(_ pair: RouteComparison.Comparison?, current: Bool, reversed: Bool) -> some View {
        if let pair { series(pair, current: current, reversed: reversed) }
        else { Text("—").foregroundStyle(.tertiary).frame(minWidth: 111, idealWidth: 135, maxWidth: 165) }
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

    private var status: some View {
        HStack(spacing: 8) {
            if advisor.busy {
                ProgressView().controlSize(.small)
                switch advisor.phase {
                case .applying: caption("Switching and verifying…")
                case .undoing: caption("Restoring…")
                case .screening: caption("Screening routes…")
                case .measuring: Text(verbatim: "\(advisor.round)/\(RouteComparison.pairCount)").monospacedDigit()
                case .loading: caption("Loading routes…")
                case .idle: EmptyView()
                }
                Spacer()
                if !advisor.committing && !advisor.automatic {
                    Button(lang.text("Cancel")) { advisor.cancelRead() }.buttonStyle(InlineActionStyle())
                }
            } else {
                if let message = advisor.message {
                    caption(message)
                } else if let result {
                    if advisor.automatic, advisor.monitor.contender != nil,
                       let before = result.currentMedian, let after = result.candidateMedian {
                        Text(lang.text("First check · %@ ms faster", String(before - after))).monospacedDigit()
                    } else if advisor.automatic && advisor.monitor.coolingDown() && advisor.comparison?.outcome == .trial {
                        caption("Waiting after a recent switch")
                    } else {
                        conclusion(result)
                    }
                }
                Spacer(minLength: 6)
                if let date = advisor.nextCheck {
                    let key = advisor.monitor.contender == nil ? "Next check %@" : "Rechecking at %@"
                    Text(lang.text(key, date.formatted(.dateTime.hour().minute().second().locale(lang.locale))))
                        .monospacedDigit().fixedSize()
                } else if let result = advisor.comparison, result.outcome == .trial {
                    TimelineView(.periodic(from: result.measuredAt, by: 5)) { time in
                        Button(lang.text("Switch and verify…")) { pending = result }
                            .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12))
                            .disabled(!result.isFresh(at: time.date))
                            .help(lang.text(result.isFresh(at: time.date) ? "Switch and verify" : "Comparison expired. Compare again before switching."))
                    }.fixedSize()
                }
            }
        }
        .font(.callout).foregroundStyle(.secondary)
        .frame(minHeight: 30)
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
        case .variable:
            if result.primary.tailWorse, let worst = result.primary.candidate.sorted.last {
                Text(lang.text("Alternative peaked at %@ ms. Keep this route.", String(worst)))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(lang.text("Faster in %@/%@ tests, but gains varied.", String(result.primary.wins), String(result.rounds.count)))
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .keep:
            if let before = result.currentMedian, let after = result.candidateMedian {
                Text(lang.text("Current route is %@ ms faster.", String(after - before)))
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .similar:
            if let threshold = result.requiredGain, let before = result.currentMedian, let after = result.candidateMedian {
                let gain = before - after
                Text(gain > 0 && gain < threshold
                     ? lang.text("%@ ms faster. Need %@ ms to switch.", String(gain), String(threshold))
                     : lang.text("No consistent gain of %@ ms.", String(threshold)))
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .incomplete: caption("Missing samples. Retest before switching.")
        }
    }

    private func caption(_ key: String) -> some View {
        Text(lang.text(key)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

import ConcertinoCore
import SwiftUI

/// Mihomo supplies a condition and an outbound chain, not a rule index.
/// Keep each controller row and attribute a connection only once.
struct RuleConnectionCatalog: Sendable {
    private struct Key: Hashable, Sendable {
        let type, payload, policy: String
    }

    struct Row: Sendable {
        let type, payload, policy: String
        let disabled: Bool
        var count = 0
    }

    private var rows: [Row] = []
    private var positions: [Key: Int] = [:]
    private var disabled: [Int] = []
    private var enabled: [Int] = []

    init(_ rules: [MihomoRule]) {
        for rule in rules {
            // A redacted condition or policy cannot identify a live rule.
            // Match itself is a genuine zero-argument rule.
            guard !rule.proxy.isEmpty,
                  !rule.payload.isEmpty || rule.type.caseInsensitiveCompare("Match") == .orderedSame else { continue }
            let key = Key(type: rule.type, payload: rule.payload, policy: rule.proxy)
            let row = Row(type: rule.type, payload: rule.payload, policy: rule.proxy, disabled: rule.disabled == true)
            let i = rows.count
            rows.append(row)
            if row.disabled { disabled.append(i) } else { enabled.append(i) }
            // Prefer the first enabled copy in controller order. A connection
            // can also outlive a rule that has since been disabled.
            if let old = positions[key], !rows[old].disabled || row.disabled { continue }
            positions[key] = i
        }
    }

    struct Snapshot: Sendable {
        let rows: [Row]
        let active: [Row]
        let idle, disabled: [Int]
        let remaining: [Int: Int]
        var count: Int { rows.count }

        func row(_ index: Int) -> Row {
            var row = rows[index]
            row.count = remaining[index] ?? 0
            return row
        }
    }

    func snapshot(_ matches: [MihomoRuleMatch: Int]) -> Snapshot {
        var counts: [Int: Int] = [:]
        for (match, count) in matches where count > 0 {
            // Chains run from the actual node to the outermost policy.
            // Never credit an inner hop or a replacement policy.
            guard let policy = match.chains.last, !policy.isEmpty,
                  let i = positions[Key(type: match.type, payload: match.payload, policy: policy)] else { continue }
            counts[i, default: 0] += count
        }
        let active = counts.keys.filter { !rows[$0].disabled }.sorted().map { i in
            var row = rows[i]
            row.count = counts[i] ?? 0
            return row
        }
        let idle = counts.isEmpty ? enabled : enabled.filter { counts[$0] == nil }
        return Snapshot(rows: rows, active: active, idle: idle, disabled: disabled, remaining: counts)
    }
}

/// Only queried while the Proxy page is visible. A controller replacement
/// invalidates the catalog even if the Unix socket path stays the same.
struct RuleConnectionSample: Equatable, Sendable {
    let controller: MihomoController
    let matches: [MihomoRuleMatch: Int]
}

struct LiveRuleConnections: View {
    let sample: RuleConnectionSample
    private struct Reading: Equatable {
        let sample: RuleConnectionSample
        let revision: UUID?
    }

    @ViewState private var catalog: (controller: MihomoController, value: RuleConnectionCatalog, revision: UUID)?
    @ViewState private var result: (controller: MihomoController, snapshot: RuleConnectionCatalog.Snapshot)?

    var body: some View {
        VStack(spacing: 0) {
            if let result, result.controller == sample.controller, result.snapshot.count > 0 {
                RuleConnectionsCard(snapshot: result.snapshot)
            }
        }
        .task(id: sample.controller) {
            let controller = sample.controller
            while !Task.isCancelled && controller.isCurrent {
                let rules = try? await controller.rules()
                guard !Task.isCancelled, controller.isCurrent else { break }
                if let rules {
                    let book = await Self.index(rules)
                    guard !Task.isCancelled, controller.isCurrent else { break }
                    catalog = (controller, book, UUID())
                } else {
                    catalog = nil
                    result = nil
                }
                do { try await Task.sleep(for: .seconds(rules == nil ? 5 : 30)) } catch { return }
            }
            if !Task.isCancelled {
                catalog = nil
                result = nil
            }
        }
        .task(id: Reading(sample: sample, revision: catalog?.revision)) {
            guard let source = catalog, source.controller == sample.controller else { return }
            let current = await Self.summarize(source.value, sample.matches)
            if !Task.isCancelled, sample.controller.isCurrent, source.revision == catalog?.revision {
                result = (sample.controller, current)
            }
        }
    }

    private nonisolated static func index(_ rules: [MihomoRule]) async -> RuleConnectionCatalog {
        RuleConnectionCatalog(rules)
    }

    private nonisolated static func summarize(_ book: RuleConnectionCatalog,
                                             _ matches: [MihomoRuleMatch: Int]) async -> RuleConnectionCatalog.Snapshot {
        book.snapshot(matches)
    }
}

struct RuleConnectionsCard: View {
    typealias Snapshot = RuleConnectionCatalog.Snapshot
    @Environment(\.appLanguage) private var lang
    @ViewState private var selection = Filter.all
    let snapshot: Snapshot

    private enum Filter: CaseIterable {
        case all, active, idle, disabled

        func count(_ snapshot: Snapshot) -> Int {
            switch self {
            case .all: snapshot.count
            case .active: snapshot.active.count
            case .idle: snapshot.idle.count
            case .disabled: snapshot.disabled.count
            }
        }

        func title(_ snapshot: Snapshot, _ lang: AppLanguage) -> String {
            let label: String
            switch self {
            case .all: return lang.text("All")
            case .active: label = lang.text("Active rules")
            case .idle: label = lang.text("Idle")
            case .disabled: label = lang.text("Disabled")
            }
            return label + " " + lang.number(count(snapshot))
        }
    }

    private var filters: [Filter] { Filter.allCases.filter { $0.count(snapshot) > 0 } }
    private var mode: Filter { selection.count(snapshot) == 0 ? .all : selection }

    var body: some View {
        let displayed = mode
        let total = displayed.count(snapshot)
        SectionCard(padding: 13) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    title.fixedSize()
                    Spacer(minLength: 0)
                    controls
                }
                VStack(alignment: .leading, spacing: 4) {
                    title
                    controls
                }
            }
            .frame(minHeight: 26)
            .padding(.bottom, 6)
            columns(nil)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Hairline()
            DetailScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(0..<total, id: \.self) { position in
                        columns(row(at: position, in: displayed))
                    }
                }
            }
            .frame(height: 32 * CGFloat(min(6, total)))
            .scrollDisabled(total <= 6)
            .id(displayed)
        }
        .onChange(of: filters) { _, valid in
            if !valid.contains(selection) || valid.count <= 2 { selection = .all }
        }
    }

    private var title: some View {
        HStack(spacing: 8) {
            CardIcon(kind: .ruleConnections, color: AppPalette.iris)
            Text(lang.text("Rule connections")).font(AppTypography.sectionTitle)
                .accessibilityAddTraits(.isHeader)
        }
    }

    @ViewBuilder private var controls: some View {
        if filters.count > 2 {
            ChartModePicker(selection: $selection, modes: filters, label: lang.text("Rule connections")) {
                $0.title(snapshot, lang)
            }
        } else if let filter = filters.last {
            Text(filter.title(snapshot, lang)).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func row(at position: Int, in mode: Filter) -> RuleConnectionCatalog.Row {
        var i = position
        if mode == .all || mode == .active {
            if i < snapshot.active.count { return snapshot.active[i] }
            i -= snapshot.active.count
        }
        if mode == .all || mode == .idle {
            if i < snapshot.idle.count { return snapshot.row(snapshot.idle[i]) }
            i -= snapshot.idle.count
        }
        return snapshot.row(snapshot.disabled[i])
    }

    private func columns(_ row: RuleConnectionCatalog.Row?) -> some View {
        let type = row.map { $0.type } ?? lang.text("Rule type")
        let condition = row.map { $0.payload.isEmpty ? "—" : $0.payload } ?? lang.text("Rule condition")
        let policy = row?.policy ?? lang.text("Policy")
        return GeometryReader { geometry in
            HStack(spacing: 10) {
                Text(verbatim: type)
                    .frame(width: min(180, geometry.size.width * 0.23), alignment: .leading)
                Text(verbatim: condition).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: policy).truncationMode(.middle)
                    .frame(width: geometry.size.width * 0.26, alignment: .leading)
                HStack(spacing: 6) {
                    if let row {
                        if row.disabled {
                            Text(lang.text("Disabled")).foregroundStyle(.secondary)
                        } else if row.count > 0 {
                            Circle().fill(AppPalette.emerald).frame(width: 6, height: 6)
                        }
                        Text(verbatim: lang.number(row.count))
                            .foregroundStyle(row.count > 0 ? Color.primary : Color.secondary)
                    } else {
                        Text(lang.text("Connections"))
                    }
                }
                .frame(width: 90, alignment: .trailing)
                .padding(.trailing, 6)
            }
            .font(.callout).monospacedDigit().lineLimit(1)
            .frame(maxHeight: .infinity)
            .help([type, condition, policy].joined(separator: " · "))
            .accessibilityElement(children: .combine)
        }
        .frame(height: 32)
    }
}

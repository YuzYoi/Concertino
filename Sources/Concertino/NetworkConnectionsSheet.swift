import SwiftUI
import ConcertinoCore

enum ConnectionScope: String, CaseIterable {
    case all = "All", proxy = "Proxy", direct = "Direct"

    func filtered(_ rows: [MihomoConnection], query: String, language: AppLanguage) -> [MihomoConnection] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if self == .all && term.isEmpty { return rows }
        return rows.filter { row in
            switch self {
            case .proxy where row.kind != .proxy, .direct where row.kind != .direct: return false
            default:
                if row.matches(term) { return true }
                guard let route = row.route else { return false }
                let label = language.proxyLabel(route)
                return label != route && label.localizedCaseInsensitiveContains(term)
            }
        }
    }
}

/// A read-only lens on the diagnostics poll. Pausing freezes the list and
/// its durations together. No second controller client or history is needed.
struct NetworkConnectionsSheet: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    let rows: [MihomoConnection]?
    let checking: Bool
    let sampledAt: Date
    @Binding var paused: Bool
    @ViewState private var query = ""
    @ViewState private var scope = ConnectionScope.all
    @FocusState private var focused: Bool

    var body: some View {
        let filtered = scope.filtered(rows ?? [], query: query, language: lang)
        VStack(alignment: .leading, spacing: 14) {
            header(count: filtered.count)
            HStack(spacing: 12) {
                LibrarySearchField(label: "Search connections", prompt: "Search apps, destinations or rules",
                                   text: $query, focused: $focused)
                    .clipShape(Capsule())
                SettingsModePicker(selection: $scope, modes: ConnectionScope.allCases, label: lang.text("Filter"),
                                   symbol: nil, title: { lang.text($0.rawValue) })
                    .frame(width: 224)
            }
            VStack(spacing: 0) {
                columns {
                    Text(lang.text("Destination"))
                } route: {
                    Text(lang.text("Route"))
                } rule: {
                    Text(lang.text("Matched rule"))
                } duration: {
                    Text(lang.text("Duration"))
                }
                .font(.callout).foregroundStyle(.secondary)
                .frame(height: 26)
                .accessibilityAddTraits(.isHeader)
                Hairline()
                if filtered.isEmpty {
                    emptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    DetailScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(filtered) { row in
                                connection(row)
                                if row.id != filtered.last?.id { Hairline() }
                            }
                        }
                        .padding(.trailing, 14)
                    }
                    .padding(.trailing, -14)
                    .id(scope)
                    .id(query)
                }
            }
        }
        .padding(22)
        .frame(width: 696, height: 466)
        .background(Surface.paper)
    }

    private func header(count: Int) -> some View {
        HStack(spacing: 10) {
            Text(lang.text("Connections")).font(AppTypography.dialogTitle)
                .accessibilityAddTraits(.isHeader)
            if let rows {
                let total = lang.number(rows.count)
                Text(verbatim: count == rows.count ? total : lang.number(count) + " / " + total)
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button(lang.text(paused ? "Resume updates" : "Pause updates")) { paused.toggle() }
                .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 12, minimumHeight: 26))
                .disabled(rows == nil && !paused)
            HeaderIconButton(action: { dismiss() }) {
                Image(systemName: "xmark").font(.system(size: 12, weight: .medium))
            }
            .keyboardShortcut(.cancelAction)
            .help(lang.text("Close")).accessibilityLabel(lang.text("Close"))
        }
    }

    @ViewBuilder private var emptyState: some View {
        if checking && rows == nil {
            DetailLoadingIndicator()
        } else if rows == nil {
            Text(lang.text("Connection status unavailable")).foregroundStyle(.secondary)
        } else {
            Text(lang.text(rows?.isEmpty == true ? "No active connections" : "No matching results"))
                .foregroundStyle(.secondary)
        }
    }

    private func columns<Destination: View, Route: View, Rule: View, Elapsed: View>(
        @ViewBuilder destination: () -> Destination, @ViewBuilder route: () -> Route,
        @ViewBuilder rule: () -> Rule, @ViewBuilder duration: () -> Elapsed
    ) -> some View {
        HStack(spacing: 12) {
            destination().frame(maxWidth: .infinity, alignment: .leading)
            route().frame(width: 146, alignment: .leading)
            rule().frame(width: 148, alignment: .leading)
            duration().frame(width: 90, alignment: .trailing)
        }
        .lineLimit(1)
    }

    private func connection(_ row: MihomoConnection) -> some View {
        let elapsed = row.startedAt.map { lang.duration(sampledAt.timeIntervalSince($0), compact: true) }
        return columns {
            pair(row.destination, row.application)
        } route: {
            pair(row.route.map(lang.proxyLabel), row.transport)
        } rule: {
            pair(row.rule, row.ruleValue)
        } duration: {
            Text(verbatim: elapsed ?? "—").monospacedDigit()
        }
        .frame(minHeight: 50)
        .contentShape(Rectangle())
        .textSelection(.enabled)
        .help(rowSummary(row))
        .accessibilityElement(children: .combine)
    }

    private func pair(_ title: String?, _ detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title ?? "—").truncationMode(.middle)
            if let detail {
                Text(verbatim: detail).font(.callout).foregroundStyle(.secondary).truncationMode(.middle)
            }
        }
    }

    private func rowSummary(_ row: MihomoConnection) -> String {
        func bytes(_ value: UInt64) -> String {
            Int64(clamping: value).formatted(.byteCount(style: .binary, spellsOutZero: false).locale(lang.locale))
        }
        let transfer = "↓ " + bytes(row.download) + "  ↑ " + bytes(row.upload)
        let address = row.address == row.destination ? nil : row.address
        return [row.destination, address, row.application, row.route.map(lang.proxyLabel), row.transport, row.rule,
                row.ruleValue, transfer].compactMap { $0 }.joined(separator: "\n")
    }
}

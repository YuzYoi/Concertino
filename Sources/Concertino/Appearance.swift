import SwiftUI
import ConcertinoCore

// The standalone 27.2 Command Line Tools ship the State property wrapper but omit the same-named macro plugin.
typealias ViewState<Value> = SwiftUI.State<Value>

enum AppAppearance: String, CaseIterable {
    case light = "Light", dark = "Dark", system = "Follow System"

    var symbol: String {
        switch self {
        case .light: "sun.max"
        case .dark: "moon"
        case .system: "desktopcomputer"
        }
    }

    var native: NSAppearance? {
        switch self {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .system: nil
        }
    }
}

extension NSWindow {
    func monitorOutsideFieldClicks() -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            if let self, let window = event.window, window === self || window.sheetParent === self {
                window.endFieldEditingOutside(event.locationInWindow)
            }
            return event
        }
    }

    private func endFieldEditingOutside(_ point: NSPoint) {
        guard attachedSheet == nil, contentLayoutRect.contains(point),
              let editor = firstResponder as? NSTextView, editor.isFieldEditor else { return }
        let field = editor.delegate as? NSTextField
        let input: NSView = field ?? editor
        guard !input.bounds.intersection(input.visibleRect).contains(input.convert(point, from: nil)) else { return }
        makeFirstResponder(nil)
    }
}

// Apply the same vertical rhythm across tabs. These are minimums so wrapping
// messages and the expanded color editor can still grow in the scroll view.
struct SettingsMetrics {
    static let controlHeight: CGFloat = 32
    let controlSpacing: CGFloat
    let rowHeight: CGFloat
    var divider: some View { Hairline().padding(.vertical, controlSpacing) }

    init(tab: SettingsTab, availableHeight: CGFloat) {
        if tab == .general {
            // The six controls, color rows and MCP rows share each extra point of spacing.
            let step = min(2, max(0, floor((availableHeight - 490) / 14)))
            controlSpacing = 8 + step
            rowHeight = 34 + step
        } else {
            let compact = availableHeight < 434
            controlSpacing = compact ? 8 : 10
            rowHeight = compact ? 34 : 38
        }
    }
}

struct SettingsHeading<Accessory: View>: View {
    let title: String
    let accessory: Accessory

    init(_ title: String, @ViewBuilder accessory: () -> Accessory = { EmptyView() }) {
        self.title = title
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: title).font(AppTypography.sectionTitle).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            accessory
        }
        .frame(minHeight: 30)
    }
}

struct SettingsView: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    @ViewState private var editingPalette: ProfileAccent.Target?
    var hasServers = false

    private static func sidebarWidth(for language: AppLanguage) -> CGFloat {
        switch language {
        case .simplifiedChinese, .traditionalChinese: 136
        case .english, .japanese: 176
        }
    }

    static func idealWidth(for language: AppLanguage) -> CGFloat {
        let content: CGFloat = language == .english || language == .japanese ? 376 : 342
        return sidebarWidth(for: language) + content + 44
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: lang.text("Settings"))
                .font(.system(size: 14, weight: .medium))
                .frame(height: DesignTokens.iconButtonSize)
                .padding(.leading, 20).padding(.top, 16)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 3) {
                    ForEach(SettingsTab.allCases, id: \.self) { item in
                        let active = item == store.settingsTab
                        RailButton(icon: .symbol(item.symbol), selected: active, fillsRow: false, action: {
                            store.openSettings(item)
                        }) {
                            Text(verbatim: lang.text(item.rawValue))
                                .fontWeight(active ? .medium : .regular)
                                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .padding(.horizontal, 10)
                .frame(width: Self.sidebarWidth(for: lang))
                .frame(maxHeight: .infinity, alignment: .top)
                .overlay(alignment: .trailing) { Hairline(axis: .vertical) }

                GeometryReader { space in
                    DetailScrollView {
                        form(SettingsMetrics(tab: store.settingsTab, availableHeight: space.size.height))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.trailing, 14).padding(.vertical, 1)
                    }
                    .id(store.settingsTab)
                    .padding(.trailing, -14)
                }
                .padding(.horizontal, 22)
            }
            .padding(.bottom, 18)
        }
    }

    @ViewBuilder
    private func form(_ metrics: SettingsMetrics) -> some View {
        switch store.settingsTab {
        case .general: general(metrics)
        case .layout: LayoutSettings(layout: store.layout(hasServers: hasServers), metrics: metrics)
        case .sources: SourceSettings(metrics: metrics)
        case .remote: RemoteAccessSettings(host: store.remote.host, language: lang)
        case .network:
            if let draft = store.proxySettings { ProxySettingsView(draft: draft, metrics: metrics) }
        }
    }

    private func general(_ metrics: SettingsMetrics) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: metrics.controlSpacing) {
                HStack {
                    Text(lang.text("Appearance"))
                    Spacer()
                    SettingsModePicker(
                        selection: $store.appearance, modes: AppAppearance.allCases,
                        label: lang.text("Appearance"), symbol: { .system($0.symbol) },
                        title: { lang.text($0.rawValue) }
                    )
                }
                ScoreThemePicker(language: lang)
                HStack {
                    Text(lang.text("Client icons"))
                    Spacer(minLength: 0)
                    SettingsModePicker(
                        selection: $store.colorAgentIcons, modes: [false, true],
                        label: lang.text("Client icons"), symbol: { .system($0 ? "paintpalette" : "circle.lefthalf.filled") },
                        title: { $0 ? lang.text("Color") : lang.text("Monochrome") }
                    )
                }
                HStack {
                    Text(lang.text("Activity chart"))
                    Spacer()
                    SettingsModePicker(
                        selection: $store.activityChartStyle, modes: ActivityChartStyle.allCases,
                        label: lang.text("Activity chart"), symbol: { .activity($0) },
                        title: { lang.text($0.rawValue) }
                    )
                }
                HStack {
                    Text(lang.text("Language"))
                    Spacer()
                    Menu {
                        Picker(lang.text("Language"), selection: Binding(get: { store.language }, set: store.selectLanguage)) {
                            ForEach(AppLanguage.allCases, id: \.self) { language in
                                Text(verbatim: language.name).tag(language)
                            }
                        }.labelsHidden().pickerStyle(.inline)
                    } label: {
                        SettingsMenuLabel(title: store.language.name, width: SettingsMenuLabel.columnWidth,
                                          height: SettingsMetrics.controlHeight)
                    }
                    .menuStyle(.button).buttonStyle(InlineActionStyle(appearance: .tinted, inset: 0)).menuIndicator(.hidden)
                    .accessibilityLabel(lang.text("Language"))
                    .accessibilityValue(store.language.name)
                }
                HStack(spacing: 12) {
                    Toggle(lang.text("Check for updates daily"), isOn: Binding(
                        get: { store.updateChecks.enabled },
                        set: {
                            store.updateChecks.enabled = $0
                            if !$0 { store.priceUpdates.cancelAutomatic() }
                        }
                    ))
                    .toggleStyle(AppSwitchStyle(labeled: true))
                    .help(lang.text("Check for app updates and API prices daily. Usage stays on this Mac."))
                    Button { store.openProductPage(.updates) } label: {
                        Text(lang.text("Check Now")).frame(width: SettingsMenuLabel.columnWidth)
                    }
                    .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 0, minimumHeight: SettingsMetrics.controlHeight))
                    .accessibilityLabel(lang.text("Check for Updates"))
                }
            }
            if !store.detectedAgents.isEmpty {
                metrics.divider
                SettingsHeading(lang.text("Colors"))
                ForEach(ProfileAccent.Target.allCases.filter(isDisplayed), id: \.self) { target in
                    ProfileAccentRow(target: target, accent: Binding(
                        get: { store.profileAccent(for: target) },
                        set: { store.setProfileAccent($0, for: target) }
                    ), editingPalette: $editingPalette)
                    .frame(minHeight: metrics.rowHeight)
                }
                metrics.divider
                MCPSettingsSection(agents: store.detectedAgents, metrics: metrics)
            }
        }
    }

    private func isDisplayed(_ target: ProfileAccent.Target) -> Bool {
        if case .agent(let agent) = target { return store.detectedAgents.contains(agent) }
        return true
    }
}

struct SettingsMenuLabel: View {
    let title: String
    let width: CGFloat?
    let height: CGFloat
    static let columnWidth = max(106, controlWidth(
        fitting: AppLanguage.allCases.map(\.name) + RouteTarget.allCases.map(\.rawValue),
        font: .preferredFont(forTextStyle: .body)
    ))

    private static let chevronWidth: CGFloat = 11
    private static let edgeInset: CGFloat = 9

    static func controlWidth(fitting titles: [String], font: NSFont) -> CGFloat {
        let widest = titles.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return ceil(widest) + chevronWidth + 2 * (edgeInset + 5)
    }

    var body: some View {
        Text(verbatim: title).lineLimit(1)
            // Center in the space before the fixed disclosure indicator.
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.trailing, Self.chevronWidth)
            .overlay(alignment: .trailing) {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: Self.chevronWidth).accessibilityHidden(true)
            }
            .padding(.horizontal, Self.edgeInset)
            .frame(width: width, height: height)
            .contentShape(Capsule())
    }
}

/// Keep one live picker, including its keyboard focus, as it moves below
/// the title. Its ideal width already accounts for the current translation.
struct DetailPageHeader: Layout {
    private let gap: CGFloat = 8
    private let row = DetailLayout.pageTitleHeight

    private func inlineWidth(_ views: Subviews) -> CGFloat {
        views.reduce(CGFloat.zero) { $0 + $1.sizeThatFits(.unspecified).width }
            + (views.count > 1 ? gap : 0)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let single = inlineWidth(subviews)
        let width = proposal.width ?? single
        let stacked = subviews.count > 1 && width < single
        return CGSize(width: width, height: stacked ? 2 * row + gap : row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let title = subviews.first else { return }
        title.place(at: CGPoint(x: bounds.minX, y: bounds.minY + row / 2), anchor: .leading,
                    proposal: ProposedViewSize(width: bounds.width, height: row))
        guard subviews.count == 2 else { return }
        let tabs = subviews[1]
        let stacked = bounds.height > row
        let width = stacked ? bounds.width : tabs.sizeThatFits(.unspecified).width
        tabs.place(at: CGPoint(x: bounds.maxX, y: bounds.maxY - row / 2), anchor: .trailing,
                   proposal: ProposedViewSize(width: width, height: row))
    }
}

struct DetailPageTabs<Mode: Hashable>: View {
    @Environment(\.appLanguage) private var lang
    @Binding var selection: Mode
    let modes: [Mode]
    let label: String
    let title: (Mode) -> String

    var body: some View {
        let segment: CGFloat = lang == .english ? 105 : lang == .japanese ? 97 : 76
        let width = segment * CGFloat(modes.count) + 6
        SettingsModePicker(selection: $selection, modes: modes, label: label, symbol: nil, title: title)
            .frame(idealWidth: width)
    }
}

enum SettingsPickerIcon: View {
    case system(String)
    case activity(ActivityChartStyle)
    case theme(ScoreTheme)

    var body: some View {
        switch self {
        case .system(let name):
            Image(systemName: name).font(.system(size: 14))
        case .theme(let choice):
            choice.pickerPath
                .stroke(style: StrokeStyle(lineWidth: 2.1, lineCap: .round, lineJoin: .round))
                .frame(width: 32, height: 32)
                .scaleEffect(18.0 / 32)
                .frame(width: 18, height: 18)
        case .activity(.score):
            StaffPickerIcon()
        case .activity(.grid):
            // Solid cells distinguish the heatmap from the outlined Overview icon.
            Path { path in
                for y: CGFloat in [0, 7] {
                    for x: CGFloat in [0, 7] {
                        path.addRoundedRect(in: CGRect(x: x, y: y, width: 6, height: 6),
                                            cornerSize: CGSize(width: 1.3, height: 1.3), style: .continuous)
                    }
                }
            }
            .fill().frame(width: 13, height: 13)
        }
    }
}

private struct StaffPickerIcon: View {
    private let spacing: CGFloat = 2.6
    // End the five lines just outside the clef, including its open counters.
    private static let gaps: [(CGFloat, CGFloat)] = [
        (8.3, 13.55), (6.7, 13.15), (5.4, 14.25), (4.8, 14.95), (5.3, 13.95)
    ]

    var body: some View {
        if let glyph = ScoreMark.shared.trebleClef, glyph.boundingBoxOfPath.height > 0 {
            // Tilt the vector paths before rasterization at the original mark's angle.
            let tilt = CGAffineTransform(translationX: 10, y: 10)
                .rotated(by: -.pi / 15).translatedBy(x: -10, y: -10)
            let bounds = glyph.boundingBoxOfPath
            let scale = 7.024 * spacing / bounds.height
            let placement = tilt.translatedBy(x: 10 - bounds.midX * scale, y: 10 + 0.94 * spacing)
                .scaledBy(x: scale, y: scale)
            ZStack {
                Path { path in
                    for (index, gap) in Self.gaps.enumerated() {
                        let y = 10 + CGFloat(index - 2) * spacing
                        path.move(to: CGPoint(x: 0.6, y: y))
                        path.addLine(to: CGPoint(x: gap.0, y: y))
                        path.move(to: CGPoint(x: gap.1, y: y))
                        path.addLine(to: CGPoint(x: 19.4, y: y))
                    }
                }
                .applying(tilt)
                .stroke(style: StrokeStyle(lineWidth: 0.85, lineCap: .round))
                .opacity(0.79)
                Path(glyph).applying(placement).fill()
            }
            .frame(width: 20, height: 20)
        } else {
            Image(systemName: "music.note").font(.system(size: 14))
        }
    }
}

struct SettingsModePicker<Mode: Hashable>: View {
    @Environment(\.font) private var inheritedFont
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @Environment(\.displayScale) private var scale
    @Binding var selection: Mode
    let modes: [Mode]
    let label: String
    let symbol: ((Mode) -> SettingsPickerIcon)?
    let title: (Mode) -> String
    @FocusState private var focused: Mode?
    private var mini: Bool { controlSize == .mini && symbol == nil }
    private var height: CGFloat {
        if mini { return 21 }
        return controlSize == .small && symbol == nil ? 26 : SettingsMetrics.controlHeight
    }

    var body: some View {
        options
            .background { selectionTrack }
            .padding(mini ? 2 : 3)
            .frame(width: symbol == nil ? nil : SettingsMenuLabel.columnWidth, height: height)
            .background(Color.primary.opacity(mini ? 0.06 : 0.08), in: Capsule())
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
            .accessibilityValue(title(selection))
    }

    private var options: some View {
        HStack(spacing: 0) {
            ForEach(modes, id: \.self) { mode in
                let name = title(mode)
                Button {
                    selection = mode
                } label: {
                    Group {
                        if let symbol {
                            symbol(mode).accessibilityHidden(true)
                        } else {
                            Text(name)
                                .font(mini ? inheritedFont : .body.weight(selection == mode ? .medium : .regular))
                                .lineLimit(1).minimumScaleFactor(mini ? 0.8 : 1)
                                .padding(.horizontal, mini ? 3 : 0)
                        }
                    }
                    .foregroundStyle(selection == mode ? Color.primary : .secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .focused($focused, equals: mode)
                .help(name).accessibilityLabel(name)
                .accessibilityAddTraits(selection == mode ? .isSelected : [])
            }
        }
        .onMoveCommand { move in
            guard let focused, let i = modes.firstIndex(of: focused) else { return }
            let step = direction == .rightToLeft ? -1 : 1
            let next: Int
            switch move {
            case .left: next = i - step
            case .right: next = i + step
            default: return
            }
            guard modes.indices.contains(next) else { return }
            let mode = modes[next]
            self.focused = mode
            selection = mode
        }
    }

    private var selectionTrack: some View {
        GeometryReader { bounds in
            let width = bounds.size.width / CGFloat(modes.count)
            let index = modes.firstIndex(of: selection) ?? 0
            let slot = direction == .rightToLeft ? modes.count - 1 - index : index
            let start = (width * CGFloat(slot) * scale).rounded() / scale
            let end = (width * CGFloat(slot + 1) * scale).rounded() / scale
            SelectionThumb()
                .frame(width: end - start, height: bounds.size.height)
                .position(x: (start + end) / 2, y: bounds.size.height / 2)
                .animation(reduceMotion ? nil : .smooth(duration: 0.34), value: slot)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

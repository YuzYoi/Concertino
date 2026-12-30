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

// Keep one form layout from the minimum window through full screen.
// Expanded editors and extra rows scroll without moving the sidebar.
struct SettingsMetrics {
    // The tallest standard form has six appearance controls and three color rows.
    static let panelHeight: CGFloat = 442
    static let controlHeight: CGFloat = 32
    let controlSpacing: CGFloat
    let rowHeight: CGFloat
    var divider: some View { Hairline().padding(.vertical, controlSpacing) }

    static func actionStyle(in lang: AppLanguage) -> InlineActionStyle {
        let font = NSFont.preferredFont(forTextStyle: .callout)
        let titles = ["Restart core", "Check Now", "Checking…", "Up to date", "Update Now",
                      "Retry check", "No update", "Unverified"].map { lang.text($0) }
        let widest = titles.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return InlineActionStyle(appearance: .tinted, inset: 7, minimumHeight: 26,
                                 minimumWidth: max(68, ceil(widest) + 14))
    }

    init(tab: SettingsTab) {
        controlSpacing = tab == .appearance ? 6 : 8
        rowHeight = tab == .appearance ? 32 : 34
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
                .font(.system(size: 14))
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
                                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .padding(.horizontal, 10)
                .frame(width: Self.sidebarWidth(for: lang))
                .frame(maxHeight: .infinity, alignment: .top)
                .overlay(alignment: .trailing) { Hairline(axis: .vertical) }

                DetailScrollView {
                    form(SettingsMetrics(tab: store.settingsTab))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 14).padding(.vertical, 1)
                }
                .id(store.settingsTab)
                .padding(.trailing, -14)
                .padding(.horizontal, 22)
            }
            .padding(.bottom, 18)
        }
    }

    @ViewBuilder
    private func form(_ metrics: SettingsMetrics) -> some View {
        switch store.settingsTab {
        case .general: general(metrics)
        case .appearance: appearance(metrics)
        case .sources: SourceSettings(metrics: metrics)
        case .network:
            VStack(alignment: .leading, spacing: 0) {
                Toggle(lang.text("Enable Network"), isOn: Binding(
                    get: { store.workspace.networkEnabled }, set: store.setNetworkEnabled
                ))
                .toggleStyle(AppSwitchStyle(labeled: true))
                .frame(minHeight: metrics.rowHeight)
                .disabled(store.proxySettings?.saving == true)
                .help(lang.text("Turning Network off keeps your profiles and any active proxy."))
                if store.workspace.networkEnabled, let draft = store.proxySettings {
                    metrics.divider
                    ProxySettingsView(draft: draft, metrics: metrics)
                }
            }
        }
    }

    private func general(_ metrics: SettingsMetrics) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: metrics.controlSpacing) {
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
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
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
                        Text(lang.text("Check Now")).font(.callout)
                    }
                    .buttonStyle(SettingsMetrics.actionStyle(in: lang))
                    .accessibilityLabel(lang.text("Check for Updates"))
                }
            }
            if !store.detectedAgents.isEmpty {
                metrics.divider
                MCPSettingsSection(agents: store.detectedAgents, metrics: metrics)
            }
        }
    }

    private func appearance(_ metrics: SettingsMetrics) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: metrics.controlSpacing) {
                HStack {
                    Text(lang.text("Color mode"))
                    Spacer()
                    SettingsModePicker(
                        selection: $store.appearance, modes: AppAppearance.allCases,
                        label: lang.text("Color mode"), symbol: { .system($0.symbol) },
                        title: { lang.text($0.rawValue) }
                    )
                }
                HStack {
                    Text(lang.text("Page color"))
                    Spacer()
                    SettingsModePicker(
                        selection: $store.pageIvory, modes: [false, true],
                        label: lang.text("Page color"), symbol: { .page(ivory: $0, selected: $0 == store.pageIvory) },
                        title: { $0 ? lang.text("Ivory") : lang.text("Original page color") }
                    )
                }
                ScoreThemePicker(language: lang, colored: $store.colorGroupAvatars)
                HStack {
                    Text(lang.text("Agent logo"))
                    Spacer()
                    SettingsModePicker(
                        selection: $store.colorAgentIcons, modes: [false, true],
                        label: lang.text("Agent logo"), symbol: SettingsPickerIcon.logoStyle,
                        title: { $0 ? lang.text("Multicolor") : lang.text("Monochrome") }
                    )
                }
                HStack {
                    Text(lang.text("Token activity calendar"))
                    Spacer()
                    SettingsModePicker(
                        selection: $store.activityChartStyle, modes: ActivityChartStyle.allCases,
                        label: lang.text("Token activity calendar"), symbol: { .activity($0) },
                        title: { lang.text($0.rawValue) }
                    )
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
        fitting: AppLanguage.allCases.map(\.name),
        font: .preferredFont(forTextStyle: .body)
    ))

    private static let chevronWidth: CGFloat = 11
    private static let edgeInset: CGFloat = 9

    static func controlWidth(fitting titles: [String], font: NSFont) -> CGFloat {
        let widest = titles.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return ceil(widest) + chevronWidth + 2 * (edgeInset + 5)
    }

    var body: some View {
        HStack(spacing: 9) {
            Text(verbatim: title).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary).frame(width: Self.chevronWidth)
                .accessibilityHidden(true)
        }
        .frame(width: width, height: height, alignment: .trailing)
        .contentShape(Rectangle())
    }
}

/// A single stationary control keeps keyboard focus while the page scrolls.
/// Loading never changes the center of the selector.
struct DetailPageTabs<Mode: Hashable>: View {
    @Binding var selection: Mode
    let modes: [Mode]
    let label: String
    var loading = false
    let title: (Mode) -> String

    var body: some View {
        SettingsModePicker(selection: $selection, modes: modes, label: label,
                           symbol: nil, presentation: .plain, title: title)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
            .overlay(alignment: .trailing) {
                DetailLoadingIndicator(active: loading).offset(x: 24).allowsHitTesting(false)
            }
    }
}

private struct PageColorSwatch: View {
    let ivory: Bool
    let selected: Bool

    var body: some View {
        Circle().fill(PagePalette.swatch(ivory: ivory))
            .overlay { Circle().strokeBorder(Color.black.opacity(0.24), lineWidth: 0.75) }
            .overlay {
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 10)).foregroundStyle(Color(white: 0.215))
                }
            }
            .frame(width: 19, height: 19)
    }
}

enum SettingsPickerIcon: View {
    case system(String)
    case avatarStyle(Bool)
    case logoStyle(Bool)
    case page(ivory: Bool, selected: Bool)
    case activity(ActivityChartStyle)
    case theme(ScoreTheme)
    case routing(ProxyMode)

    var body: some View {
        switch self {
        case .system(let name):
            Image(systemName: name).font(.system(size: 14))
        case .routing(let mode):
            let name = switch mode {
            case .rule: "signpost.right.and.left"
            case .global: "globe.americas"
            case .direct: "powerplug"
            }
            Image(systemName: name).resizable().scaledToFit().frame(width: 12, height: 12)
        case .avatarStyle(false):
            Image(systemName: "pencil").font(.system(size: 15))
        case .avatarStyle(true):
            Image(systemName: "paintbrush.pointed.fill").font(.system(size: 14))
                .symbolRenderingMode(.palette).foregroundStyle(Color.blue, Color.orange)
        case .logoStyle(false):
            Image(systemName: "circle.lefthalf.filled").font(.system(size: 14))
        case .logoStyle(true):
            Image(systemName: "paintpalette").font(.system(size: 14))
                .symbolRenderingMode(.multicolor)
        case .page(let ivory, let selected):
            PageColorSwatch(ivory: ivory, selected: selected)
        case .theme(let choice):
            choice.pickerPath
                .stroke(style: StrokeStyle(lineWidth: 2.1, lineCap: .round, lineJoin: .round))
                .frame(width: 32, height: 32)
                .scaleEffect(18.0 / 32)
                .frame(width: 18, height: 18)
        case .activity(let style):
            SharedChartMark(grid: style == .grid)
        }
    }
}

struct SettingsModePicker<Mode: Hashable>: View {
    enum Presentation { case segmented, plain }

    @Environment(\.isEnabled) private var enabled
    @Environment(\.font) private var inheritedFont
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @Environment(\.displayScale) private var scale
    @Binding var selection: Mode
    let modes: [Mode]
    let label: String
    let symbol: ((Mode) -> SettingsPickerIcon)?
    var presentation: Presentation = .segmented
    var locked = false
    var onLastLabelInset: ((CGFloat) -> Void)?
    let title: (Mode) -> String
    @Namespace private var pickerBounds
    @FocusState private var focused: Mode?
    @ViewState private var hovered: Mode?
    private var canSelect: Bool { enabled && !locked }
    private var mini: Bool { controlSize == .mini && presentation == .plain }
    private var labeledIcons: Bool { presentation == .plain && symbol != nil }
    private var height: CGFloat {
        if mini { return 21 }
        return controlSize == .small && (presentation == .plain || symbol == nil) ? 26 : SettingsMetrics.controlHeight
    }

    var body: some View {
        Group {
            if presentation != .segmented {
                options.frame(height: height).coordinateSpace(name: pickerBounds)
            } else {
                options
                    .background { selectionTrack }
                    .padding(3)
                    .frame(width: symbol == nil ? nil : SettingsMenuLabel.columnWidth, height: height)
                    .background(PagePaint(.track, over: Color.primary.opacity(0.08)), in: Capsule())
            }
        }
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
                    let option = Group {
                        if presentation == .plain, let symbol {
                            HStack(spacing: 6) {
                                symbol(mode).accessibilityHidden(true)
                                Text(name).font(mini ? inheritedFont : .body).lineLimit(1)
                            }
                            .background {
                                if mini, mode == modes.last, let onLastLabelInset {
                                    Color.clear.onGeometryChange(for: CGFloat.self) { frame in
                                        (frame.bounds(of: .named(pickerBounds))?.maxX ?? frame.size.width) - frame.size.width
                                    } action: { onLastLabelInset($0) }
                                }
                            }
                            .padding(.trailing, mode == modes.last ? 0 : 14)
                            .fixedSize(horizontal: true, vertical: false)
                        } else if let symbol {
                            symbol(mode).accessibilityHidden(true)
                        } else {
                            Text(name)
                                .font(mini ? inheritedFont : .body)
                                .lineLimit(1).fixedSize(horizontal: mini, vertical: false)
                                .padding(.horizontal, mini ? 3 : (presentation == .segmented ? 0 : 11))
                        }
                    }
                    .foregroundStyle(selection == mode || (canSelect && hovered == mode) ? Color.primary : .secondary)
                    .frame(maxWidth: presentation == .plain && !mini ? nil : .infinity,
                           maxHeight: .infinity,
                           alignment: labeledIcons ? .leading : .center)
                    .contentShape(Rectangle())
                    if labeledIcons {
                        option.onHover { inside in
                            if inside { hovered = mode }
                            else if hovered == mode { hovered = nil }
                        }
                    } else {
                        option
                    }
                }
                .buttonStyle(.plain)
                // Keep the focus target in place while a mode change is in flight.
                .disabled(locked)
                .focusable(interactions: presentation == .segmented ? .activate : .automatic)
                .focusEffectDisabled(presentation != .segmented && !NSApplication.shared.isFullKeyboardAccessEnabled)
                .focused($focused, equals: mode)
                .help(name).accessibilityLabel(name)
                .accessibilityAddTraits(selection == mode ? .isSelected : [])
                if labeledIcons, !mini, mode != modes.last {
                    // Extend the 14 pt label inset equally when the dashboard has room.
                    Spacer(minLength: 0).frame(maxWidth: 22)
                }
            }
        }
        .onMoveCommand { move in
            guard canSelect, let focused, let i = modes.firstIndex(of: focused) else { return }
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

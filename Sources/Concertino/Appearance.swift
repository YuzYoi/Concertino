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

struct SettingsView: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @ViewState private var editingPalette: ProfileAccent.Target?
    var hasServers = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(lang.text("Settings")).font(.title2.weight(.semibold))
            HStack(spacing: 4) {
                ForEach(SettingsTab.allCases, id: \.self) { tab in
                    let active = tab == store.settingsTab
                    Button { store.settingsTab = tab } label: {
                        Text(lang.text(tab.rawValue))
                            .font(.body.weight(active ? .semibold : .regular))
                            .foregroundStyle(active ? .primary : .secondary)
                            .frame(maxWidth: .infinity, minHeight: 28)
                            .background {
                                if active {
                                    RoundedRectangle(cornerRadius: 7)
                                        .fill(scheme == .dark ? Color.white.opacity(0.14) : .white)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.055)))
            ScrollView {
                Group {
                    switch store.settingsTab {
                    case .general: general
                    case .layout: LayoutSettings(layout: store.layout(hasServers: hasServers))
                    case .sources: SourceSettings()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 14).padding(.vertical, 3)
            }
            .id(store.settingsTab)
            .padding(.trailing, -14)
            .frame(height: 363)
            HStack {
                if store.settingsTab == .layout {
                    Button(lang.text("Reset layout")) { store.workspace.resetLayout() }
                        .buttonStyle(InlineActionStyle())
                }
                Spacer()
                Button(lang.text("Done")) { dismiss() }
                    .buttonStyle(InlineActionStyle(appearance: .primary, inset: 16))
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 466)
            .background { SettingsInitialFocus().allowsHitTesting(false).accessibilityHidden(true) }
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 8) {
                HStack {
                    Text(lang.text("Appearance"))
                    Spacer()
                    SettingsModePicker(
                        selection: $store.appearance, modes: AppAppearance.allCases,
                        label: lang.text("Appearance"), symbol: { $0.symbol },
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
                        SettingsMenuLabel(title: store.language.name, width: 106, height: 30, centersTitle: true)
                    }
                    .menuStyle(.button).buttonStyle(InlineActionStyle(appearance: .tinted, inset: 0)).menuIndicator(.hidden)
                    .accessibilityLabel(lang.text("Language"))
                    .accessibilityValue(store.language.name)
                }
            }
            if !store.detectedAgents.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text(lang.text("Colors")).font(.headline)
                    ForEach(ProfileAccent.Target.allCases.filter(isDisplayed), id: \.self) { target in
                        ProfileAccentRow(target: target, accent: Binding(
                            get: { store.profileAccent(for: target) },
                            set: { store.setProfileAccent($0, for: target) }
                        ), editingPalette: $editingPalette)
                    }
                }
                Divider()
                MCPSettingsSection(agents: store.detectedAgents)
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
    let width: CGFloat
    let height: CGFloat
    var centersTitle = false

    private static let chevronWidth: CGFloat = 11
    private static let titleInset = chevronWidth + 6
    private static let edgeInset: CGFloat = 9

    static func leadingWidth(fitting titles: [String], font: NSFont) -> CGFloat {
        let widest = titles.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return ceil(widest) + titleInset + 2 * edgeInset + 3
    }

    var body: some View {
        Text(verbatim: title).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: centersTitle ? .center : .leading)
            .padding(.leading, Self.titleInset)
            .padding(.trailing, centersTitle ? Self.titleInset : 0)
            .overlay(alignment: .leading) {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: Self.chevronWidth).accessibilityHidden(true)
            }
            .padding(.horizontal, Self.edgeInset)
            .frame(width: width, height: height)
            .contentShape(Capsule())
    }
}

private struct SettingsInitialFocus: NSViewControllerRepresentable {
    func makeNSViewController(context: Context) -> Controller { Controller() }
    func updateNSViewController(_ controller: Controller, context: Context) {}

    final class Controller: NSViewController {
        override func loadView() { view = NSView() }

        override func viewDidAppear() {
            super.viewDidAppear()
            view.window?.makeFirstResponder(nil)
        }
    }
}

private struct SettingsModePicker<Mode: Hashable>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @Binding var selection: Mode
    let modes: [Mode]
    let label: String
    let symbol: (Mode) -> String
    let title: (Mode) -> String
    @FocusState private var focused: Mode?

    var body: some View {
        options
            .background { selectionTrack }
            .padding(3)
            .frame(width: 106, height: 32)
            .background(Color.primary.opacity(0.08), in: Capsule())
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
                    Image(systemName: symbol(mode))
                        .font(.system(size: 14, weight: .regular))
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
            SelectionThumb()
                .frame(width: width, height: bounds.size.height)
                .position(x: width * (CGFloat(slot) + 0.5), y: bounds.size.height / 2)
                .animation(reduceMotion ? nil : .smooth(duration: 0.34), value: slot)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

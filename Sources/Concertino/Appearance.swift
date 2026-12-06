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

struct NativeGlass: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        NativeGlassRepresentable(reduceTransparency: reduceTransparency)
            .id(reduceTransparency)
    }
}

private struct NativeGlassRepresentable: NSViewRepresentable {
    let reduceTransparency: Bool

    func makeNSView(context: Context) -> NSView {
        if !reduceTransparency, !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                let glass = NSGlassEffectView()
                glass.cornerRadius = 16
                glass.contentView = NSView()
                return glass
            }
            #else
            if #available(macOS 26, *),
               let type = NSClassFromString("NSGlassEffectView") as? NSView.Type {
                let glass = type.init()
                if glass.responds(to: Selector(("setCornerRadius:"))) { glass.setValue(16, forKey: "cornerRadius") }
                if glass.responds(to: Selector(("setContentView:"))) { glass.setValue(NSView(), forKey: "contentView") }
                return glass
            }
            #endif
        }
        let visual = NSVisualEffectView()
        visual.blendingMode = .behindWindow
        visual.material = .sidebar
        visual.state = .followsWindowActiveState
        return visual
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct SettingsView: View {
    @Environment(\.appLanguage) private var lang
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @ViewState private var editingPalette: Agent?
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(lang.text("Settings")).font(.title2.weight(.semibold))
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
                    Text(lang.text("Menu bar animation"))
                    Spacer()
                    SettingsModePicker(
                        selection: $store.menuBarLogoFlows, modes: [false, true],
                        label: lang.text("Menu bar animation"), symbol: { $0 ? "play" : "pause" },
                        title: { lang.text($0 ? "Continuous motion" : "Still") }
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
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .accessibilityLabel(lang.text("Language"))
                    .accessibilityValue(store.language.name)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                Text(lang.text("Profile colors")).font(.headline)
                ForEach(Agent.allCases, id: \.self) { agent in
                    ProfileAccentRow(agent: agent, accent: Binding(
                        get: { store.profileAccent(for: agent) },
                        set: { store.setProfileAccent($0, for: agent) }
                    ), editingPalette: $editingPalette)
                }
            }
            Divider()
            MCPSettingsSection()
            HStack {
                Spacer()
                Button(lang.text("Done")) { dismiss() }
                    .buttonBorderShape(.capsule).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 404)
            .background { SettingsInitialFocus().allowsHitTesting(false).accessibilityHidden(true) }
    }

}

struct SettingsMenuLabel: View {
    let title: String
    let width: CGFloat
    let height: CGFloat
    var centersTitle = false

    var body: some View {
        let chevronWidth: CGFloat = 11
        let titleInset = chevronWidth + 6
        Text(verbatim: title).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: centersTitle ? .center : .leading)
            .padding(.leading, titleInset)
            .padding(.trailing, centersTitle ? titleInset : 0)
            .overlay(alignment: .leading) {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: chevronWidth).accessibilityHidden(true)
            }
            .padding(.horizontal, 9)
            .frame(width: width, height: height)
            .background { capsuleBackground.allowsHitTesting(false) }
            .contentShape(Capsule())
    }

    @ViewBuilder private var capsuleBackground: some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            Capsule().fill(.clear).glassEffect(.regular, in: Capsule())
        } else {
            fallback
        }
        #else
        fallback
        #endif
    }

    private var fallback: some View {
        Capsule().fill(Surface.selection.opacity(0.65))
            .overlay { Capsule().strokeBorder(Surface.rule) }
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
    @Environment(\.colorScheme) private var scheme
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
            highlight
                .frame(width: width, height: bounds.size.height)
                .position(x: width * (CGFloat(slot) + 0.5), y: bounds.size.height / 2)
                .animation(reduceMotion ? nil : .smooth(duration: 0.34), value: slot)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    @ViewBuilder private var highlight: some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            Capsule().fill(Color.white.opacity(scheme == .dark ? 0.12 : 0.65))
                .glassEffect(.regular, in: Capsule())
        } else {
            materialHighlight
        }
        #else
        materialHighlight
        #endif
    }

    private var materialHighlight: some View {
        Capsule().fill(.regularMaterial)
            .overlay { Capsule().strokeBorder(Surface.rule) }
    }
}

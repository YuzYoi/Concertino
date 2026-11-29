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

struct NativeGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        // Use the public AppKit glass view when installed, including builds made with an older SDK.
        if #available(macOS 26, *), !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
           let type = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            let glass = type.init()
            glass.setValue(16, forKey: "cornerRadius")
            glass.setValue(NSView(), forKey: "contentView")
            return glass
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
                    AppearancePicker(selection: $store.appearance)
                }
                HStack {
                    Text(lang.text("Language"))
                    Spacer()
                    Menu {
                        Picker(lang.text("Language"), selection: $store.language) {
                            ForEach(AppLanguage.allCases, id: \.self) { language in
                                Text(verbatim: language.name).tag(language)
                            }
                        }.labelsHidden().pickerStyle(.inline)
                    } label: {
                        HStack {
                            Text(verbatim: store.language.name)
                            Spacer()
                            Image(systemName: "chevron.down").font(.caption2)
                        }
                        .padding(.horizontal, 12)
                        .frame(width: 106, height: 30)
                        .background(Surface.selection.opacity(0.65), in: Capsule())
                        .overlay { Capsule().strokeBorder(Surface.rule) }
                        .contentShape(Capsule())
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
            HStack {
                Spacer()
                Button(lang.text("Done")) { dismiss() }
                    .buttonBorderShape(.capsule).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 404)
    }
}

private struct AppearancePicker: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Binding var selection: AppAppearance
    @Namespace private var glass
    @FocusState private var focused: AppAppearance?

    var body: some View {
        options
            .background {
                #if compiler(>=6.2)
                if #available(macOS 26, *) {
                    GlassEffectContainer(spacing: 0) { selectionTrack }
                } else {
                    selectionTrack
                }
                #else
                selectionTrack
                #endif
            }
        .padding(3)
        .frame(width: 106, height: 32)
        .background(Color.primary.opacity(0.08), in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(lang.text("Appearance"))
    }

    private var options: some View {
        HStack(spacing: 0) {
            ForEach(AppAppearance.allCases, id: \.self) { mode in
                let title = lang.text(mode.rawValue)
                Button {
                    select(mode)
                } label: {
                    Image(systemName: mode.symbol)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(selection == mode ? Color.primary : .secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .focused($focused, equals: mode)
                .help(title).accessibilityLabel(title)
                .accessibilityAddTraits(selection == mode ? .isSelected : [])
            }
        }
        .onMoveCommand { direction in
            guard let focused, let i = AppAppearance.allCases.firstIndex(of: focused) else { return }
            let next: Int
            switch direction {
            case .left: next = i - 1
            case .right: next = i + 1
            default: return
            }
            guard AppAppearance.allCases.indices.contains(next) else { return }
            let mode = AppAppearance.allCases[next]
            self.focused = mode
            select(mode)
        }
    }

    private var selectionTrack: some View {
        HStack(spacing: 0) {
            ForEach(AppAppearance.allCases, id: \.self) { mode in
                Color.clear.overlay { if selection == mode { highlight } }
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func select(_ mode: AppAppearance) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.26)) { selection = mode }
    }

    @ViewBuilder private var highlight: some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            Capsule().fill(Color.white.opacity(scheme == .dark ? 0.12 : 0.65))
                .glassEffect(.regular, in: Capsule())
                .glassEffectID("selection", in: glass)
                .glassEffectTransition(.matchedGeometry)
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
            .matchedGeometryEffect(id: "selection", in: glass)
    }
}

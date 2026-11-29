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
            HStack {
                Text(lang.text("Appearance"))
                Spacer()
                Picker(lang.text("Appearance"), selection: $store.appearance) {
                    ForEach(AppAppearance.allCases, id: \.self) { mode in
                        let title = lang.text(mode.rawValue)
                        Group {
                            if let icon = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: title) {
                                Image(nsImage: icon)
                            } else {
                                Text(title)
                            }
                        }.help(title).tag(mode)
                    }
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            Picker(lang.text("Language"), selection: $store.language) {
                ForEach(AppLanguage.allCases, id: \.self) { language in Text(verbatim: language.name).tag(language) }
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
            HStack { Spacer(); Button(lang.text("Done")) { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(24).frame(width: 404)
    }
}

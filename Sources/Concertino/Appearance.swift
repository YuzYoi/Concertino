import SwiftUI
import ConcertinoCore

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
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(lang.text("Settings")).font(.title2.weight(.semibold))
            Picker(lang.text("Language"), selection: $store.language) {
                ForEach(AppLanguage.allCases, id: \.self) { language in Text(verbatim: language.name).tag(language) }
            }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                Text(lang.text("Profile colors")).font(.headline)
                ForEach(Agent.allCases, id: \.self) { agent in
                    HStack(spacing: 8) {
                        AgentIcon(agent: agent, size: 16)
                        Text(agent.name)
                        Spacer()
                        ColorPicker(lang.text("%@ profile color", agent.name),
                                    selection: Binding(get: { store.profileColor(for: agent) },
                                                       set: { store.setProfileColor($0, for: agent) }),
                                    supportsOpacity: false)
                            .labelsHidden()
                    }
                }
            }
            HStack { Spacer(); Button(lang.text("Done")) { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(24).frame(width: 310)
    }
}

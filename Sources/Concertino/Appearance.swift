import SwiftUI
import ConcertinoCore

enum Interface {
    static let locale = Locale(identifier: "en_US")
    static func timestamp(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().hour().minute().locale(locale))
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
    @AppStorage("interfaceLanguage") private var language = "en"
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Settings").font(.title2.weight(.semibold))
            Picker("Language", selection: $language) { Text("English").tag("en") }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                Text("Profile colors").font(.headline)
                ForEach(Agent.allCases, id: \.self) { agent in
                    HStack(spacing: 8) {
                        AgentIcon(agent: agent, size: 16)
                        Text(agent.name)
                        Spacer()
                        ColorPicker("\(agent.name) profile color",
                                    selection: Binding(get: { store.profileColor(for: agent) },
                                                       set: { store.setProfileColor($0, for: agent) }),
                                    supportsOpacity: false)
                            .labelsHidden()
                    }
                }
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(24).frame(width: 310)
            .onAppear { if language != "en" { language = "en" } }
    }
}

import SwiftUI

extension RemoteDesign.Appearance {
    var scheme: ColorScheme? {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: nil
        }
    }
}

struct PairedDesign: View {
    @EnvironmentObject private var desk: PhoneWorkspace
    @Environment(\.dynamicTypeSize) private var typeSize
    let mac: UUID

    var body: some View {
        if mac == desk.peer, let current = desk.design {
            let height: CGFloat = (current.ivory == nil ? 492 : 548) + (current.coloredAvatars == nil ? 0 : 50)
            DesignPanel(value: Binding(get: { desk.design ?? current }, set: { value in
                if mac == desk.peer { desk.changeDesign(value) }
            }), editable: desk.canEditDesign, issue: desk.designIssue)
                .preferredColorScheme(current.appearance.scheme)
                .presentationDetents(typeSize >= .xxLarge ? [.large] : [.height(height), .large])
        }
    }
}

private struct DesignPanel: View {
    var page = PhonePage()
    @Binding var value: RemoteDesign
    let editable: Bool
    let issue: RemoteProblem?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    @State private var editing: Tone?

    private enum Tone: Int, Identifiable, CaseIterable {
        case combined, codex, antigravity
        var id: Self { self }
        var key: WritableKeyPath<RemoteDesign, Int> {
            switch self {
            case .combined: \.combined
            case .codex: \.codex
            case .antigravity: \.antigravity
            }
        }
        var title: Text {
            switch self {
            case .combined: Text("Combined")
            case .codex: Text(verbatim: "Codex")
            case .antigravity: Text(verbatim: "Antigravity")
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    choices("Appearance", $value.appearance, [.light, .dark, .system], name: {
                        switch $0 {
                        case .light: "Light"
                        case .dark: "Dark"
                        case .system: "Follow System"
                        }
                    }) { item in
                        Image(systemName: item == .light ? "sun.max" : item == .dark ? "moon" : "iphone")
                    }
                    if let ivory = Binding($value.ivory) {
                        choices("Page color", ivory, [false, true], name: {
                            $0 ? "Ivory" : "Original"
                        }) { item in
                            Circle().fill(PagePalette.swatch(ivory: item))
                                .overlay {
                                    Circle().strokeBorder(Color.primary.opacity(scheme == .dark ? 0.55 : 0.4), lineWidth: 1)
                                }
                                .overlay {
                                    if item == ivory.wrappedValue {
                                        Image(systemName: "checkmark").font(.system(size: 10))
                                            .foregroundStyle(Self.color(0x373738))
                                    }
                                }
                                .frame(width: 17, height: 17)
                        }
                    }
                    choices("Group theme", $value.theme, [.music, .mystery], name: {
                        $0 == .music ? "Music" : "Detective Conan"
                    }) { item in
                        let theme: ScoreTheme = item == .music ? .music : .mystery
                        theme.pickerPath
                            .stroke(style: StrokeStyle(lineWidth: 2.1, lineCap: .round, lineJoin: .round))
                            .frame(width: 32, height: 32).scaleEffect(0.625)
                    }
                    if let avatars = Binding($value.coloredAvatars) {
                        choices("Group avatars", avatars, [false, true], name: {
                            $0 ? "Multicolor" : "Line art"
                        }, identifier: {
                            $0 ? "design.groupAvatars.color" : "design.groupAvatars.line"
                        }) { colored in
                            Image(systemName: colored ? "paintpalette" : "pencil.tip")
                        }
                    }
                    choices(value.coloredAvatars == nil ? "Icon style" : "Agent logo", $value.colored, [false, true], name: {
                        $0 ? "Multicolor" : "Monochrome"
                    }, identifier: {
                        $0 ? "design.agentLogo.color" : "design.agentLogo.mono"
                    }) { colored in
                        Image(systemName: colored ? "paintpalette" : "circle.lefthalf.filled")
                    }
                    choices("Activity chart", $value.chart, [.score, .grid], name: {
                        $0 == .grid ? "Heatmap" : "Sheet music"
                    }) { style in
                        SharedChartMark(grid: style == .grid)
                            .foregroundStyle(Color(uiColor: style == value.chart ? .label : .secondaryLabel))
                    }
                }
                .listRowSeparator(.hidden)
                .listRowBackground(page.row)
                .listSectionSeparator(.hidden, edges: .top)
                Section {
                    ForEach(Tone.allCases) { tone in
                        let rgb = value[keyPath: tone.key]
                        Button { editing = tone } label: {
                            pair {
                                HStack(spacing: 10) {
                                    if tone == .combined {
                                        ConcertinoSymbol().frame(width: 22, height: 22)
                                    } else {
                                        AgentMark(agent: tone == .codex ? "Codex" : "Antigravity", side: 22)
                                    }
                                    tone.title
                                }
                            } trailing: {
                                HStack(spacing: 10) {
                                    Text(verbatim: ProfileAccent.hex(rgb)).font(.callout.monospaced()).foregroundStyle(.secondary)
                                    Self.swatch(rgb, side: 22)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 3, leading: 18, bottom: 3, trailing: 18))
                        .accessibilityLabel(tone.title)
                        .accessibilityValue(Text(verbatim: ProfileAccent.hex(rgb)))
                    }
                }
                .listRowSeparator(.hidden)
                .listRowBackground(page.row)
                .listSectionSeparator(.hidden)
            }
            .listStyle(.plain)
            .phonePanel(page)
            .listSectionSpacing(18)
            .environment(\.colorAgentIcons, value.colored)
            .disabled(!editable)
            .navigationTitle("Design")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                if !editable || issue != nil {
                    Group {
                        if issue == .stale { Text("Changed on Mac. Choose again.") }
                        else if let issue, issue != .readOnly { Text(verbatim: issue.message) }
                        else { Text("Read only") }
                    }
                    .font(.footnote).foregroundStyle(.secondary).padding()
                }
            }
            .sheet(item: $editing) { tone in
                ColorSheet(title: tone.title, rgb: Binding(
                    get: { value[keyPath: tone.key] },
                    set: { if editable && value[keyPath: tone.key] != $0 { value[keyPath: tone.key] = $0 } }
                ))
                .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
                .preferredColorScheme(value.appearance.scheme)
                .modifier(PrivateContent())
            }
            .onChange(of: issue) { _, next in
                if let next, next != .readOnly {
                    let message = next == .stale ? String(localized: "Changed on Mac. Choose again.") : next.message
                    AccessibilityNotification.Announcement(message).post()
                }
            }
            .onChange(of: editable) { _, allowed in if !allowed { editing = nil } }
        }
    }

    private func pair<Leading: View, Trailing: View>(
        @ViewBuilder _ leading: () -> Leading, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            leading().frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func choices<Item: Hashable, Mark: View>(
        _ title: LocalizedStringKey, _ selection: Binding<Item>, _ items: [Item],
        name: @escaping (Item) -> LocalizedStringKey,
        identifier: @escaping (Item) -> String? = { _ in nil },
        @ViewBuilder mark: @escaping (Item) -> Mark
    ) -> some View {
        pair { Text(title) } trailing: {
            HStack(spacing: 0) {
                ForEach(items, id: \.self) { item in
                    let selected = item == selection.wrappedValue
                    let choice = Button {
                        if editable && !selected { selection.wrappedValue = item }
                    } label: {
                        mark(item).font(.system(size: 16, weight: .medium))
                            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(selected ? Color.primary : .secondary)
                            .background {
                                if selected {
                                    Capsule()
                                        .fill(Color(uiColor: .tertiarySystemBackground))
                                        .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
                                        .padding(.horizontal, 2).padding(.vertical, 7)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(name(item)))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    if let id = identifier(item) { choice.accessibilityIdentifier(id) }
                    else { choice }
                }
            }
            .frame(width: typeSize >= .xxLarge ? nil : 156)
            .background {
                Capsule().fill(Color(uiColor: .quaternarySystemFill)).padding(.vertical, 5)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(title))
        }
        .listRowInsets(EdgeInsets(top: 3, leading: 18, bottom: 3, trailing: 18))
    }

    private static func color(_ rgb: Int) -> Color {
        Color(red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    private static func swatch(_ rgb: Int, side: CGFloat) -> some View {
        Circle().fill(color(rgb)).overlay { Circle().stroke(.primary.opacity(0.15), lineWidth: 0.5) }
            .frame(width: side, height: side)
    }

    private struct ColorSheet: View {
        private var page = PhonePage()
        let title: Text
        @Binding var rgb: Int
        @State private var base: Int
        @Environment(\.dismiss) private var dismiss
        @Environment(\.self) private var environment
        @State private var hex: String

        init(title: Text, rgb: Binding<Int>) {
            self.title = title
            _rgb = rgb
            _base = State(initialValue: rgb.wrappedValue)
            _hex = State(initialValue: ProfileAccent.hex(rgb.wrappedValue))
        }

        private var stale: Bool { rgb != base && selected != rgb }

        private func reload() {
            base = rgb
            hex = ProfileAccent.hex(rgb)
        }

        private var selected: Int? { ProfileAccent.parseHex(hex) }
        private var custom: Binding<Color> {
            Binding {
                color(selected ?? rgb)
            } set: { next in
                let sample = next.resolve(in: environment)
                func byte(_ value: Float) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
                hex = ProfileAccent.hex(byte(sample.red) << 16 | byte(sample.green) << 8 | byte(sample.blue))
            }
        }

        var body: some View {
            NavigationStack {
                List {
                    if stale {
                        Button(action: reload) {
                            Label("Load the new color from Mac", systemImage: "arrow.clockwise")
                                .font(.callout).frame(minHeight: 44)
                        }
                        .onAppear { AccessibilityNotification.Announcement(String(localized: "Load the new color from Mac")).post() }
                        .listRowBackground(page.row)
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 44)), count: 4), spacing: 0) {
                        ForEach(ProfileAccent.Preset.allCases, id: \.rawValue) { preset in
                            if let choice = preset.rgb {
                                Button { hex = ProfileAccent.hex(choice) } label: {
                                    swatch(choice, side: 28)
                                        .overlay {
                                            if selected == choice { Circle().stroke(.primary, lineWidth: 2).padding(-4) }
                                        }
                                        .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text(LocalizedStringKey(preset.rawValue)))
                                .accessibilityAddTraits(selected == choice ? .isSelected : [])
                            }
                        }
                    }
                    .listRowBackground(page.row)
                    ColorPicker("Custom", selection: custom, supportsOpacity: false)
                        .frame(minHeight: 44).listRowBackground(page.row)
                    LabeledContent("HEX") {
                        TextField("HEX", text: $hex)
                            .accessibilityHint(Text(verbatim: "#RRGGBB")).keyboardType(.asciiCapable).textInputAutocapitalization(.characters)
                            .autocorrectionDisabled().font(.body.monospaced())
                            .multilineTextAlignment(.trailing).foregroundStyle(selected == nil ? Color.red : .primary)
                            .frame(minHeight: 44)
                    }
                    .listRowBackground(page.row)
                }
                .listStyle(.plain)
                .phonePanel(page)
                .onChange(of: rgb) { old, next in
                    if selected == old || selected == next { reload() }
                }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            guard let selected, !stale else { return }
                            if selected != rgb { rgb = selected }
                            dismiss()
                        }.disabled(selected == nil || stale)
                    }
                }
            }
        }
    }
}

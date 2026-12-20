import SwiftUI
import ConcertinoCore

private extension NSColor {
    convenience init(profileRGB rgb: Int) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                  blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

extension Color {
    init(profileRGB rgb: Int) { self.init(nsColor: NSColor(profileRGB: rgb)) }
}

struct ProfileAccentRow: View {
    @Environment(\.appLanguage) private var lang
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let target: ProfileAccent.Target
    @Binding var accent: ProfileAccent
    @Binding var editingPalette: ProfileAccent.Target?
    @FocusState private var hexFocused: Bool
    @ViewState private var draft: String?
    @ViewState private var showHexError = false

    private static let controlGap: CGFloat = 6
    private static let hexWidth: CGFloat = 106
    // Size for every choice in this language so switching colors never moves the menu.
    private static let presetWidths = Dictionary(uniqueKeysWithValues: AppLanguage.allCases.map { language in
        let titles = ProfileAccent.Preset.allCases.map { language.text($0.rawValue) }
        return (language, SettingsMenuLabel.controlWidth(fitting: titles, font: .preferredFont(forTextStyle: .callout)))
    })
    private var presetWidth: CGFloat { Self.presetWidths[lang] ?? 82 }

    private var rgb: Int { accent.rgb }
    private var hex: String { ProfileAccent.hex(rgb) }
    private var title: String {
        switch target {
        case .agent(let agent): return agent.name
        case .combinedActivity: return lang.text("Combined activity")
        }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            HStack(spacing: Self.controlGap) {
                Group {
                    switch target {
                    case .agent(let agent):
                        AgentIcon(agent: agent)
                    case .combinedActivity:
                        Image(systemName: UsageOverview.symbol).font(.system(size: 14))
                    }
                }
                .frame(width: 18, height: 16)
                .padding(.trailing, 3)
                .accessibilityHidden(true)
                Text(verbatim: title).font(.body).lineLimit(1).minimumScaleFactor(0.95)
                Spacer(minLength: 4)
                presetMenu
                hexControl
            }
            if showHexError {
                Text(lang.text("Enter six hex digits, such as #A67DF2."))
                    .font(.caption).foregroundStyle(.red)
                    .transition(reduceMotion ? .identity : .opacity)
            }
            if editingPalette == target {
                AccentSpectrum(rgb: Binding(get: { rgb }, set: { value in
                    draft = nil
                    showHexError = false
                    accent.setCustom(value)
                }))
                .frame(width: presetWidth + Self.controlGap + Self.hexWidth)
                .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86), value: editingPalette == target)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: showHexError)
    }

    private var presetMenu: some View {
        Menu {
            Picker(lang.text("%@ color", title), selection: Binding(
                get: { accent.preset },
                set: { preset in
                    hexFocused = false
                    draft = nil
                    showHexError = false
                    accent.select(preset)
                    editingPalette = preset == .custom ? target : nil
                }
            )) {
                ForEach(ProfileAccent.Preset.allCases, id: \.self) { preset in
                    Label { Text(lang.text(preset.rawValue)) } icon: { Self.menuDot(preset) }
                        .tag(preset)
                }
            }.pickerStyle(.inline).labelsHidden()
        } label: {
            SettingsMenuLabel(title: lang.text(accent.preset.rawValue), width: presetWidth, height: 30)
                .font(.callout)
        }
        .menuStyle(.button).buttonStyle(InlineActionStyle(appearance: .tinted, inset: 0)).menuIndicator(.hidden)
        .frame(width: presetWidth, height: 30)
        .accessibilityLabel(lang.text("%@ color", title))
        .accessibilityValue(lang.text(accent.preset.rawValue))
    }

    private var hexControl: some View {
        HStack(spacing: 5) {
            Button {
                hexFocused = false
                editingPalette = editingPalette == target ? nil : target
            } label: {
                Circle().fill(Color(profileRGB: rgb))
                    .overlay { Circle().strokeBorder(.primary.opacity(0.14), lineWidth: 0.6) }
                    .frame(width: 14, height: 14)
                    .frame(width: 22, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(lang.text("Choose a color for %@", title))
            .accessibilityLabel(lang.text("Choose a color for %@", title))
            TextField("", text: Binding(get: { draft ?? hex }, set: { text in
                draft = text
                showHexError = false
                if let value = ProfileAccent.parseHex(text) { accent.setCustom(value) }
            }))
            .font(.system(.callout, design: .monospaced))
            .textFieldStyle(.plain).focused($hexFocused)
            .accessibilityLabel(lang.text("%@ hex color", title))
            .onSubmit {
                if ProfileAccent.parseHex(draft ?? hex) == nil { showHexError = true }
                else { hexFocused = false }
            }
            .onChange(of: hexFocused) { _, focused in
                if !focused { draft = nil; showHexError = false }
            }
        }
        .padding(.horizontal, 8).frame(width: Self.hexWidth, height: 30)
        .background { FieldSurface() }
        .overlay {
            if showHexError || hexFocused {
                Capsule().strokeBorder(showHexError ? Color.red : Color.accentColor, lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
    }

    @MainActor private static var dotCache: [ProfileAccent.Preset: Image] = [:]

    @MainActor private static func menuDot(_ preset: ProfileAccent.Preset) -> Image {
        if let cached = dotCache[preset] { return cached }
        let dot = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            if let rgb = preset.rgb {
                NSColor(profileRGB: rgb).setFill()
                circle.fill()
            } else {
                // Custom opens the spectrum. Give it the same icon column as the fixed colors.
                NSGradient(colors: [.systemPink, .systemOrange, .systemYellow, .systemTeal, .systemIndigo])?
                    .draw(in: circle, angle: 45)
            }
            return true
        }
        let image = Image(nsImage: dot).renderingMode(.original)
        dotCache[preset] = image
        return image
    }
}

private struct AccentSpectrum: View {
    private struct HSB {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        init(rgb: Int) {
            NSColor(profileRGB: rgb).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
        }
        var rgb: Int {
            let color = NSColor(colorSpace: .sRGB, hue: hue, saturation: saturation, brightness: brightness, alpha: 1)
            func byte(_ component: CGFloat) -> Int { min(255, max(0, Int((component * 255).rounded()))) }
            return byte(color.redComponent) << 16 | byte(color.greenComponent) << 8 | byte(color.blueComponent)
        }
    }
    @Environment(\.appLanguage) private var lang
    @Binding private var rgb: Int
    @ViewState private var selection: HSB

    init(rgb: Binding<Int>) {
        _rgb = rgb
        _selection = State(initialValue: HSB(rgb: rgb.wrappedValue))
    }

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { area in
                ZStack {
                    Color(hue: selection.hue, saturation: 1, brightness: 1)
                    LinearGradient(colors: [.white, .white.opacity(0)], startPoint: .leading, endPoint: .trailing)
                    LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom)
                    marker.position(x: position(selection.saturation, in: area.size.width),
                                    y: position(1 - selection.brightness, in: area.size.height))
                }
                .clipShape(RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                    var next = selection
                    next.saturation = fraction(gesture.location.x, in: area.size.width)
                    next.brightness = 1 - fraction(gesture.location.y, in: area.size.height)
                    apply(next)
                })
            }
            .frame(height: 84)
            .accessibilityRepresentation {
                VStack {
                    Slider(value: component(\.saturation)) { Text(lang.text("Saturation")) }
                    Slider(value: component(\.brightness)) { Text(lang.text("Brightness")) }
                }
            }
            GeometryReader { area in
                let colors = (0...6).map { Color(hue: Double($0) / 6, saturation: 1, brightness: 1) }
                ZStack {
                    Capsule().fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                        .frame(height: 8)
                    marker.position(x: position(selection.hue, in: area.size.width), y: area.size.height / 2)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                    component(\.hue).wrappedValue = fraction(gesture.location.x, in: area.size.width)
                })
            }
            .frame(height: 16)
            .accessibilityRepresentation { Slider(value: component(\.hue)) { Text(lang.text("Hue")) } }
        }
        .padding(8)
        .background(Surface.selection.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
        .onChange(of: rgb) { _, value in
            // An achromatic color has no hue; preserve the position the user chose on the hue strip.
            if value != selection.rgb {
                var next = HSB(rgb: value)
                if next.saturation == 0 { next.hue = selection.hue }
                selection = next
            }
        }
    }

    private var marker: some View {
        Circle().strokeBorder(.white, lineWidth: 2).frame(width: 11, height: 11)
            .shadow(color: .black.opacity(0.65), radius: 1)
    }
    private func position(_ value: CGFloat, in length: CGFloat) -> CGFloat { 5.5 + value * (length - 11) }
    private func fraction(_ position: CGFloat, in length: CGFloat) -> CGFloat {
        min(1, max(0, (position - 5.5) / max(1, length - 11)))
    }
    private func component(_ key: WritableKeyPath<HSB, CGFloat>) -> Binding<CGFloat> {
        Binding(get: { selection[keyPath: key] }, set: { value in
            var next = selection
            next[keyPath: key] = value
            apply(next)
        })
    }
    private func apply(_ next: HSB) {
        selection = next
        rgb = next.rgb
    }
}

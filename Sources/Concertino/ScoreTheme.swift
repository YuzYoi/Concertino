import SwiftUI
import UniformTypeIdentifiers

enum ScoreTheme: String, CaseIterable {
    case music, mystery, classic

    static let preferenceKey = "concertino.scoreTheme"
    static let count = ScoreDrawing.count

    // Use the same small vector drawings as the sidebar, with a single
    // inherited stroke so selection and dark mode can change the ink.
    var pickerPath: Path {
        switch self {
        case .music: return Self.motif(0, mystery: false)
        case .mystery: return Self.motif(4, mystery: true)
        case .classic:
            var bubble = ScoreDrawing.Stroke()
            bubble.move(9, 5)
            bubble.to(23, 5)
            bubble.curve(27, 5, 29, 7.5, 29, 11)
            bubble.to(29, 18)
            bubble.curve(29, 22, 27, 24, 23, 24)
            bubble.to(16, 24)
            bubble.to(9, 28.5)
            bubble.to(9, 24)
            bubble.curve(5, 24, 3, 21.5, 3, 18)
            bubble.to(3, 11)
            bubble.curve(3, 7.5, 5, 5, 9, 5)
            bubble.close()
            bubble.line(10, 12, 22, 12)
            bubble.line(10, 17, 18, 17)
            return bubble.path
        }
    }

    private static func motif(_ index: Int, mystery: Bool) -> Path {
        let drawing = ScoreDrawing.artwork(index, size: 18, mystery: mystery)
        var path = drawing.ink.path
        path.addPath(drawing.trim.path)
        let rotated = path.applying(CGAffineTransform(rotationAngle: drawing.angle * .pi / 180))
        let box = rotated.boundingRect
        return rotated.offsetBy(dx: 16 - box.midX, dy: 16 - box.midY)
    }

    func title(_ language: AppLanguage) -> String {
        switch self {
        case .music: language.text("Music")
        case .mystery: language.text("Mystery")
        case .classic: language.text("Classic")
        }
    }

    // A session keeps its drawing across relaunches, sorting and theme changes.
    // Swift's built-in Hasher uses a fresh seed in each process.
    static func index(for id: String) -> Int {
        let hash = id.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        return Int(hash % UInt64(count))
    }

    static func slot(_ index: Int) -> Int {
        let remainder = index % count
        return remainder < 0 ? remainder + count : remainder
    }

}

struct ScoreMotif: View {
    @AppStorage(ScoreTheme.preferenceKey) private var selected = ScoreTheme.music
    private let index: Int
    private let size: CGFloat
    private let theme: ScoreTheme?

    init(_ index: Int, size: CGFloat, theme: ScoreTheme? = nil) {
        self.index = ScoreTheme.slot(index)
        self.size = size
        self.theme = theme
    }

    var body: some View {
        let choice = theme ?? selected
        ScoreGlyph(index: index, size: size, mystery: choice == .mystery)
    }
}

struct ScoreThemePicker: View {
    @AppStorage(ScoreTheme.preferenceKey) private var selected = ScoreTheme.music
    @ObservedObject private var library = PortraitLibrary.shared
    @ViewState private var importing = false
    @ViewState private var removing = false
    @ViewState private var failed = false
    let language: AppLanguage

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(verbatim: language.text("Icon theme"))
                Spacer()
                SettingsModePicker(selection: $selected, modes: ScoreTheme.allCases, label: language.text("Icon theme"),
                                   symbol: SettingsPickerIcon.theme, title: { $0.title(language) })
            }
            if selected == .mystery {
                HStack(spacing: 12) {
                    Text(verbatim: language.text("Portraits"))
                    Spacer()
                    if library.local != nil {
                        Button(language.text("Remove portraits")) { removing = true }
                            .buttonStyle(TextActionStyle(color: .secondary))
                    }
                    Button(language.text(library.local == nil ? "Import portraits…" : "Replace portraits…")) {
                        importing = true
                    }
                    .buttonStyle(InlineActionStyle(appearance: .tinted, inset: 10, minimumHeight: 28))
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                try library.replace(with: result.get())
                selected = .mystery
            } catch { failed = true }
        }
        .confirmationDialog(language.text("Remove local portraits?"), isPresented: $removing, titleVisibility: .visible) {
            Button(language.text("Remove"), role: .destructive) {
                do { try library.remove() } catch { failed = true }
            }
            Button(language.text("Cancel"), role: .cancel) {}
        }
        .alert(language.text("Couldn’t update portraits"), isPresented: $failed) {
            Button(language.text("OK")) {}
        } message: { Text(language.text("Choose a Concertino portrait set with 12 vector drawings.")) }
    }
}

import SwiftUI

/// Rooms, conversations and members store slots. Theme and color are display choices.
enum ScoreTheme: String, CaseIterable, Sendable {
    case music, mystery

    static let preferenceKey = "concertino.scoreTheme"
    static let count = ScoreDrawing.count

    var rooms: ScoreDrawing.Collection { self == .music ? .instruments : .clues }

    static func slot(_ index: Int) -> Int {
        let remainder = index % count
        return remainder < 0 ? remainder + count : remainder
    }

    // Use each slot once before reusing it. Never renumber existing objects.
    static func nextSlot<S: Sequence>(in occupied: S) -> Int where S.Element == Int {
        var frequency = [Int](repeating: 0, count: count)
        for index in occupied { frequency[slot(index)] += 1 }
        return frequency.indices.min { frequency[$0] < frequency[$1] } ?? 0
    }
}

#if os(iOS)
private struct DisplayTheme: EnvironmentKey {
    static let defaultValue = ScoreTheme.music
}

extension EnvironmentValues {
    var scoreTheme: ScoreTheme {
        get { self[DisplayTheme.self] }
        set { self[DisplayTheme.self] = newValue }
    }
}
#endif

struct RoomMark: View {
    #if os(macOS)
    @AppStorage(ScoreTheme.preferenceKey) private var theme = ScoreTheme.music
    #else
    @Environment(\.scoreTheme) private var theme
    #endif
    let index: Int
    let size: CGFloat

    var body: some View {
        ScoreGlyph(index: ScoreTheme.slot(index), size: size, collection: theme.rooms)
    }
}

/// The two small theme-picker marks retain their original 32-unit paths.
/// Group and member avatars are rendered from the vector catalogue below.
struct ScoreDrawing {
    static let count = 12
    enum Collection: CaseIterable { case instruments, players, clues, detectives }
    var ink = Stroke()
    var trim = Stroke()
    var angle: Double = 0

    struct Stroke {
        private(set) var path = Path()
        mutating func move(_ x: CGFloat, _ y: CGFloat) { path.move(to: CGPoint(x: x, y: y)) }
        mutating func to(_ x: CGFloat, _ y: CGFloat) { path.addLine(to: CGPoint(x: x, y: y)) }
        mutating func line(_ x: CGFloat, _ y: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
            move(x, y)
            to(x2, y2)
        }
        mutating func quad(_ a: CGFloat, _ b: CGFloat, _ x: CGFloat, _ y: CGFloat) {
            path.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: a, y: b))
        }
        mutating func curve(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ x: CGFloat, _ y: CGFloat) {
            path.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: a, y: b), control2: CGPoint(x: c, y: d))
        }
        mutating func ring(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
            path.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        }
    }
}

struct ScoreGlyph: View {
    @Environment(\.colorGroupAvatars) private var colored
    let index: Int
    let size: CGFloat
    let collection: ScoreDrawing.Collection

    var body: some View {
        let slot = ScoreTheme.slot(index)
        switch collection {
        case .instruments:
            GroupVector(section: colored ? .instrumentsColor : .instruments, slot: slot, size: size)
        case .players:
            GroupVector(section: colored ? .playersColor : .players, slot: slot, size: size)
        case .detectives:
            if colored {
                GroupVector(section: .detectivesColor, slot: slot, size: size)
            } else {
                DetectiveInk(index: slot, size: size)
            }
        case .clues:
            GroupVector(section: colored ? .cluesColor : .clues, slot: slot, size: size)
        }
    }
}

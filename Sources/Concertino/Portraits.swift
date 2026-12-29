import SwiftUI

/// Only the ink paths are retained. The surface beneath a portrait shows
/// through its cutouts in either appearance, even over a selected row.
struct PortraitSheet: Sendable {
    private enum Ink: String, Decodable { case paper, carbon }

    private struct Pack: Decodable {
        struct Command: Decodable { let path: String; let ink: Ink }
        let version: Int
        let faces: [[Command]]
    }
    let faces: [Path]
    static let maxSize = 512 * 1024
    enum Failure: Error { case invalid }

    init(_ data: Data) throws {
        guard data.count <= Self.maxSize else { throw Failure.invalid }
        let pack = try JSONDecoder().decode(Pack.self, from: data)
        // Both precisions normalize to the same canvas before the first render.
        guard (1...2).contains(pack.version), pack.faces.count == ScoreTheme.count else { throw Failure.invalid }
        let precision: CGFloat = pack.version == 2 ? 8 : 1
        faces = try pack.faces.map { face in
            guard face.map(\.ink) == [.carbon] || face.map(\.ink) == [.paper, .carbon] else {
                throw Failure.invalid
            }
            // Older drawings include a backing. Validate it, but never draw it.
            if face.count == 2 { _ = try Self.decode(face[0].path, precision: precision) }
            guard let ink = face.last else { throw Failure.invalid }
            let path = try Self.decode(ink.path, precision: precision)
            let bounds = path.boundingRect
            guard min(bounds.width, bounds.height) >= 384 else { throw Failure.invalid }
            return path
        }
    }

    // Read the four drawing commands explicitly. Reject open contours,
    // non-finite values and excessive coordinates before drawing them.
    private static func decode(_ code: String, precision: CGFloat) throws -> Path {
        guard code.utf8.count <= 32_768 else { throw Failure.invalid }
        var open = false, drawn = false
        var values: [CGFloat] = []
        var path = Path()
        for token in code.utf8.split(separator: 32) {
            if let head = token.first, head >= 48, head <= 57 {
                guard values.count < 6, token.count <= 4, token.allSatisfy({ (48...57).contains($0) }) else {
                    throw Failure.invalid
                }
                let coordinate = token.reduce(0) { $0 * 10 + Int($1) - 48 }
                // A curve's control points may extend slightly beyond its hull.
                guard CGFloat(coordinate) <= 1280 * precision else { throw Failure.invalid }
                values.append(CGFloat(coordinate) / precision)
                continue
            }
            guard token.count == 1, let command = token.first else { throw Failure.invalid }
            switch command {
            case 109 where values.count == 2 && !open: // m
                path.move(to: CGPoint(x: values[0], y: values[1]))
                open = true
                drawn = false
            case 108 where values.count == 2 && open: // l
                path.addLine(to: CGPoint(x: values[0], y: values[1]))
                drawn = true
            case 99 where values.count == 6 && open: // c
                path.addCurve(to: CGPoint(x: values[4], y: values[5]),
                              control1: CGPoint(x: values[0], y: values[1]),
                              control2: CGPoint(x: values[2], y: values[3]))
                drawn = true
            case 104 where values.isEmpty && open && drawn: // h
                path.closeSubpath()
                open = false
            default: throw Failure.invalid
            }
            values.removeAll(keepingCapacity: true)
        }
        guard !open, values.isEmpty, !path.isEmpty,
              CGRect(x: 0, y: 0, width: 1024, height: 1024).contains(path.boundingRect)
        else { throw Failure.invalid }
        return path
    }

    // Both clients render the same numbered drawings. Preferences and
    // group history never contain paths to artwork or a copy of the drawings.
    static let bundled: PortraitSheet? = {
        #if os(iOS)
        let url = Bundle.main.url(forResource: "GroupMembers", withExtension: "json")
        #else
        let url = AppResources.bundle.url(forResource: "GroupMembers", withExtension: "json", subdirectory: "Marks")
        #endif
        guard let url else { return nil }
        return try? load(url)
    }()

    static func load(_ url: URL) throws -> PortraitSheet {
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, size > 0, size <= maxSize else { throw Failure.invalid }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: maxSize + 1), data.count == size else { throw Failure.invalid }
        return try PortraitSheet(data)
    }
}

/// A group badge is always an object. Only a member can have a portrait.
enum GroupIconRole {
    case room, member

    @MainActor @ViewBuilder func mark(_ index: Int, size: CGFloat) -> some View {
        switch self {
        case .room: RoomMark(index: index, size: size)
        case .member: PlayerFace(index, size: size)
        }
    }
}

struct PlayerFace: View {
    #if os(macOS)
    @AppStorage(ScoreTheme.preferenceKey) private var selected = ScoreTheme.music
    #else
    @Environment(\.scoreTheme) private var selected
    #endif
    let index: Int
    let size: CGFloat

    init(_ index: Int, size: CGFloat) {
        self.index = ScoreTheme.slot(index)
        self.size = size
    }

    var body: some View {
        ScoreGlyph(index: index, size: size, collection: selected == .mystery ? .detectives : .players)
    }
}

struct DetectiveInk: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let index: Int
    let size: CGFloat

    var body: some View {
        if let sheet = PortraitSheet.bundled {
            let ink = sheet.faces[index]
            let line = scheme == .dark
                ? Color(.sRGB, red: 235 / 255, green: 235 / 255, blue: 237 / 255)
                : Color(.sRGB, red: 23 / 255, green: 23 / 255, blue: 27 / 255)
            let highContrast = contrast == .increased
            Canvas { context, bounds in
                guard bounds.width > 0 else { return }
                let scale = bounds.width / 1024
                context.scaleBy(x: scale, y: scale)
                context.fill(ink, with: .color(line), style: FillStyle(eoFill: true))
                if highContrast {
                    context.stroke(ink, with: .color(line),
                                   style: StrokeStyle(lineWidth: 0.08 / scale, lineJoin: .round))
                }
            }.frame(width: size, height: size).accessibilityHidden(true)
        } else {
            // Keep navigation usable even if the app bundle is incomplete.
            Image(systemName: "person")
                .font(.system(size: size * 0.69))
                .frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}

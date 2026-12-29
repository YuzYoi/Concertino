import ConcertinoCore
import SwiftUI

/// Local vector paths, neutral ink and an optional backing for dark mode.
/// Neither the format nor the renderer supports scripts, fonts, text or links.
struct PortraitSheet {
    enum Ink: String, Decodable {
        case paper, carbon

        func color(dark: Bool) -> Color {
            switch self {
            case .carbon: Color(profileRGB: dark ? 0xEBEBED : 0x17171B)
            case .paper: Color(profileRGB: 0xF2F2F3)
            }
        }
    }

    struct Layer {
        let path: Path
        let ink: Ink
    }

    private struct Pack: Decodable {
        struct Command: Decodable { let path: String; let ink: Ink }
        let version: Int
        let faces: [[Command]]
    }
    let faces: [[Layer]]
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
            let layers = try face.map { Layer(path: try Self.decode($0.path, precision: precision), ink: $0.ink) }
            guard let bounds = layers.last?.path.boundingRect, min(bounds.width, bounds.height) >= 384 else {
                throw Failure.invalid
            }
            return layers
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

    static func read(_ url: URL) throws -> Data {
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, size > 0, size <= maxSize else { throw Failure.invalid }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: maxSize + 1), data.count == size else { throw Failure.invalid }
        return data
    }
}

/// User artwork is never part of the group database, outgoing prompts or
/// iPhone snapshots. Only its slot number belongs to the room.
@MainActor final class PortraitLibrary: ObservableObject {
    static let shared = PortraitLibrary()
    private let file: URL?
    @Published private(set) var local: PortraitSheet?

    init(file: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        .first?.appendingPathComponent("io.github.idealstarry.concertino/Portraits/Local.json")) {
        self.file = file
        if let file, let data = try? PortraitSheet.read(file) { local = try? PortraitSheet(data) }
    }

    func replace(with url: URL) throws {
        guard let file else { throw PortraitSheet.Failure.invalid }
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        let data = try PortraitSheet.read(url)
        let next = try PortraitSheet(data)
        let parent = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: .atomic)
        local = next
    }

    func remove() throws {
        if let file, FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
        local = nil
    }
}

struct PlayerFace: View {
    @AppStorage(ScoreTheme.preferenceKey) private var selected = ScoreTheme.music
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ObservedObject private var library = PortraitLibrary.shared
    let index: Int
    let size: CGFloat
    let override: ScoreTheme?

    init(_ index: Int, size: CGFloat, theme: ScoreTheme? = nil) {
        self.index = ScoreTheme.slot(index)
        self.size = size
        override = theme
    }

    private var sheet: PortraitSheet? {
        (override ?? selected) == .mystery ? library.local : nil
    }

    var body: some View {
        if let sheet {
            let face = sheet.faces[index]
            let paper = scheme == .dark && face.first?.ink == .paper
            let line = PortraitSheet.Ink.carbon.color(dark: scheme == .dark && !paper)
            let highContrast = contrast == .increased
            Canvas { context, bounds in
                guard bounds.width > 0, let ink = face.last else { return }
                let scale = bounds.width / 1024
                context.scaleBy(x: scale, y: scale)
                let fill = FillStyle(eoFill: true)
                if paper {
                    let backing = GraphicsContext.Shading.color(PortraitSheet.Ink.paper.color(dark: true))
                    context.stroke(ink.path, with: backing,
                                   style: StrokeStyle(lineWidth: max(14, 1.45 / scale), lineJoin: .round))
                    context.fill(face[0].path, with: backing, style: fill)
                }
                // Keep the same eyes, hair and negative space at every size.
                context.fill(ink.path, with: .color(line), style: fill)
                if highContrast {
                    context.stroke(ink.path, with: .color(line),
                                   style: StrokeStyle(lineWidth: 0.08 / scale, lineJoin: .round))
                }
            }.frame(width: size, height: size).accessibilityHidden(true)
        } else {
            ScoreMotif(index, size: size * 0.87, theme: override ?? selected)
                .frame(width: size, height: size)
        }
    }
}


/// A member's chosen portrait follows the conversation into the reader
/// and project studio. No title or message is needed to derive the fallback.
struct SessionFace: View {
    @EnvironmentObject private var store: AppStore
    let session: Session
    let size: CGFloat

    var body: some View {
        BoundFace(shelf: store.groups, id: session.id, size: size)
    }

    private struct BoundFace: View {
        @ObservedObject var shelf: GroupShelf
        let id: String
        let size: CGFloat

        var body: some View {
            let owner = shelf.owner(of: id)
            let chosen = owner?.profile.members.first { $0.sessionID == id }
            PlayerFace(chosen?.motif ?? ScoreTheme.index(for: id), size: size)
        }
    }
}

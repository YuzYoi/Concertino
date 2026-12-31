import AppKit
import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum ReaderScreenshotChecks {
    static func run() async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: home) }
        let id = UUID().uuidString.lowercased()
        let session = "codex/" + id
        let root = home.appendingPathComponent("visualizations/2026/12/20/" + id, isDirectory: true)
        let folder = root.appendingPathComponent("screens", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("预览 1.png")
        let path = file.path(percentEncoded: true)
        let markup = "![截图](\(path))"
        let documents = MessageDocuments(home: home)
        var body = MessageBody(text: markup, terms: [], documents: documents,
                               typography: TranscriptTypography(windowWidth: 970), assistantSession: session)
        func hasImage(_ doc: MessageDocument) -> Bool {
            doc.blocks.contains { if case .screenshot = $0 { return true }; return false }
        }
        try expect(!hasImage(body.renderedDocument), "Shared Markdown must not load files by default")
        body.showsSessionScreenshots = true
        guard case .screenshot(let photo, let alt) = body.renderedDocument.blocks.first, alt == "截图" else {
            throw AppCheckFailure("The ordinary reader lost the assistant screenshot or its fallback")
        }
        try expect(!hasImage(documents.document(markup)) &&
                   !hasImage(documents.document(markup, assistant: false, screenshotsFor: session)) &&
                   !hasImage(documents.document(markup, screenshotsFor: "antigravity/" + id)) &&
                   !hasImage(documents.document(markup, screenshotsFor: "codex/" + UUID().uuidString.lowercased())),
                   "Cached screenshot access leaked to another role, view or session")
        func parse(_ text: String) -> MessageDocument { documents.document(text, screenshotsFor: session) }
        let blocks = parse("[说明](https://example.com)\n\(markup)\n后文").blocks
        guard blocks.count == 3, case .paragraph(let before) = blocks[0], case .screenshot = blocks[1],
              case .paragraph(let after) = blocks[2], before.content.runs.first?.link?.host == "example.com",
              String(after.content.characters) == "后文" else { throw AppCheckFailure("Broken screenshot order or prose") }
        let math = parse("$x^2$\n\(markup)\n$y^2$").blocks
        guard math.count == 3, case .typeset = math[0], case .screenshot = math[1], case .typeset = math[2] else {
            throw AppCheckFailure("Screenshots must not swallow the surrounding math")
        }
        let other = root.appendingPathComponent("other.jpg").path(percentEncoded: true)
        let pair = parse("\(markup)\n![](\(other))").blocks
        guard pair.count == 2, case .screenshot(let first, _) = pair[0], case .screenshot(let second, "") = pair[1],
              first == photo, first != second, await TranscriptPictures.shared.load(second) == nil else {
            throw AppCheckFailure("Adjacent or missing screenshots lost their original slots")
        }
        let fence = String(repeating: "\u{60}", count: 3)
        for sample in ["[\(markup)](https://example.com)", "[\(markup)](invalid destination)", "[链接](\(path))",
                       "<code>\(markup)</code>", "<a href=\"https://example.com\">\(markup)</a>", "\\\(markup)", "> \(markup)",
                       "\u{60}\(markup)\u{60}", "\(fence)md\n\(markup)\n\(fence)", "    \(markup)"] {
            try expect(!hasImage(parse(sample)), "Code, link or quotation acquired screenshot access")
        }
        let base = String(other.dropLast("other.jpg".count))
        for outside in ["file://" + path, "https://example.org" + path, "//example.org" + path,
                        "screens/test.png", home.path + "/preview.png", base + "../other.png",
                        base + "%2e%2e/other.png", base + ".hidden.png", path + "#hash", path + "?x=1",
                        path.replacingOccurrences(of: "/screens/", with: "/screens%2F")] {
            try expect(!hasImage(parse("![示例](\(outside))")), "An untrusted Markdown path qualified")
        }
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2000, pixelsHigh: 100,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        guard let data = bitmap?.representation(using: .png, properties: [:]) else {
            throw AppCheckFailure("Cannot prepare test image")
        }
        try data.write(to: file)
        let image = await TranscriptPictures.shared.load(photo)
        try expect(image?.width == 1600 && image?.height == 80, "Reader did not bound its decoded thumbnail")
        try expect(VisualizationFile.read(file.path, sessionID: session, home: home) == nil,
                   "Inline screenshot access must not change the HTML figure boundary")
        try files.linkItem(at: file, to: home.appendingPathComponent("other.png"))
        try expect(photo.data() == nil, "A hard link was read")
        try files.removeItem(at: file)
        try files.createSymbolicLink(at: file, withDestinationURL: home.appendingPathComponent("other.png"))
        try expect(photo.data() == nil, "An image replaced by a symlink was read")
        try files.removeItem(at: file)
        try Data("damaged".utf8).write(to: file)
        try expect(await TranscriptPictures.shared.load(photo) == nil, "A damaged screenshot was displayed")
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 15 * 1024 * 1024 + 1)
        try handle.close()
        try expect(photo.data() == nil, "A screenshot exceeded the attachment byte budget")
        try data.write(to: file)
        let moved = home.appendingPathComponent("elsewhere")
        try files.moveItem(at: folder, to: moved)
        try files.createSymbolicLink(at: folder, withDestinationURL: moved)
        try expect(photo.data() == nil, "The directory changed after parsing and escaped the session")
    }
}

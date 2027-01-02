import Foundation
import SwiftUI
import SystemConfiguration
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum WorkspaceChecks {
    static func run() async throws {
        let suite = "io.github.idealstarry.concertino.check." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        try clientRows(home, defaults)
        try dockIcons(home, defaults)
        try systemIcons()
        let mono = try agentIcons(colored: false)
        let color = try agentIcons(colored: true)
        // A malformed path can lose a lobe without changing its outer bounds.
        try expect(zip(mono, color).allSatisfy { abs($0 - $1) <= 2 },
                   "Switching to color should preserve the outline of each agent mark")
        try brandAndMotifs()
        try usageIcons()
        try layout(defaults)
        try windowSurfaces()
        try pageColors()
        try expect(NetworkTab.sections == [.proxy, .ip] &&
                   NetworkTab.profiles.section == .proxy && NetworkTab.rules.section == .proxy &&
                   NetworkTab.sections.allSatisfy { $0 == $0.section } &&
                   CardIcon.Kind.network.symbolName == NetworkTab.symbol,
                   "The single Network destination should open on proxy controls")
        let split = 800 + 36 + 2 * (DetailLayout.pageInset + DesignTokens.cardPadding)
        try expect(NetworkVPSView.diagramWidth(in: split - 1) == nil &&
                   NetworkVPSView.diagramWidth(in: split) == 360 &&
                   (NetworkVPSView.diagramWidth(in: 1500) ?? 0) > 500,
                   "Stack the VPS results below the graph until both columns fit, then use the full pane")
        try proxyColumns()
        let marks = CardIcon.Kind.allCases.map(\.symbolName)
        try expect(Set(marks).count == marks.count &&
                   marks.allSatisfy { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil },
                   "Give distinct destinations such as nodes and subagents their own native symbols")
        let activity = ScoreMark.activity
        let box = CGRect(x: 0, y: 0, width: 18, height: 18)
        try expect(activity.opacity > 0 && activity.opacity < 1 &&
                   [activity.foreground, activity.background].allSatisfy { !$0.isEmpty && box.contains($0.boundingBoxOfPath) },
                   "Keep both layers of the Bravura activity mark inside the card heading")
        try navigation(home, defaults)
        try await agentSelection(home, defaults)
        try recoverPreferences(defaults)
        try foreground(defaults)
        try foregroundRetention()
        try allAppTime(home)
        try installedSources(home, defaults)
        try await vpn(home)
    }

    private static func proxyColumns() throws {
        let gap: CGFloat = 18
        let threshold = 420 + 660 + gap + 2 * DetailLayout.pageInset
        let compact = ProxyPageLayout(pane: threshold - 1, gap: gap, showsTraffic: true)
        let split = ProxyPageLayout(pane: threshold, gap: gap, showsTraffic: true)
        let full = ProxyPageLayout(pane: 2400, gap: gap, showsTraffic: true)
        let quiet = ProxyPageLayout(pane: 1500, gap: gap, showsTraffic: false)
        try expect(compact.controlsWidth == nil && compact.vpsPane == compact.pane &&
                   split.controlsWidth == 420 && full.controlsWidth == 570 &&
                   full.dashboardPane == full.vpsPane && NetworkVPSView.diagramWidth(in: full.vpsPane) == nil &&
                   DetailLayout.contentWidth(in: quiet.dashboardPane) + gap + quiet.vpsPane == quiet.pane,
                   "Stack small panes, keep the controls together on large displays and reuse an empty traffic column")
        func height(_ layout: ProxyPageLayout) -> CGFloat {
            let board = layout {
                Color.clear.frame(height: 300)
                Color.clear.frame(minHeight: 210, idealHeight: 210, maxHeight: .infinity)
                Color.clear.frame(height: 280)
                Color.clear.frame(height: 200)
            }
            .frame(width: DetailLayout.contentWidth(in: layout.pane))
            return NSHostingView(rootView: board).fittingSize.height
        }
        try expect(height(compact) == 990 + 3 * gap && height(split) == 580 + gap,
                   "The plot and controls share a baseline only in the wide layout. All cards must remain reachable")
    }

    // Equal SwiftUI frames can hide different amounts of padding in the vector artwork.
    private static func clientRows(_ home: URL, _ defaults: UserDefaults) throws {
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home), appInstallations: [:])
        let metrics = SettingsMetrics(tab: .sources)
        func ink(_ view: some View, width: Int, heading: Int = 0) throws -> [Bool] {
            let renderer = ImageRenderer(content: view.frame(width: 455, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(AppEnvironment(store: store)).environment(\.displayScale, 2))
            renderer.scale = 2
            guard let image = renderer.cgImage else { throw AppCheckFailure("Missing client rows") }
            let pixels = NSBitmapImageRep(cgImage: image)
            return (heading * 2..<image.height).map { y in
                (0..<width * 2).contains { x in (pixels.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.25 }
            }
        }
        let reference = try ink(VStack(spacing: 0) {
            ForEach(Agent.allCases, id: \.self) { agent in
                RailGlyph(icon: .agent(agent)).frame(minHeight: metrics.rowHeight)
            }
        }, width: 18)
        let colors = VStack(spacing: 0) {
            ForEach(Agent.allCases, id: \.self) { agent in
                ProfileAccentRow(agent: agent, accent: .constant(ProfileAccent()), editingPalette: .constant(nil))
                    .frame(minHeight: metrics.rowHeight)
            }
        }
        let rows = try [
            ink(SourceSettings(metrics: metrics), width: 18, heading: 30),
            ink(MCPSettingsSection(agents: Agent.allCases, metrics: metrics), width: 18, heading: 30),
            ink(colors, width: 18)
        ]
        try expect(reference.contains(true) && rows.allSatisfy { $0.starts(with: reference) },
                   "Both client marks should match the sidebar in every settings pane")
    }

    private static func dockIcons(_ home: URL, _ defaults: UserDefaults) throws {
        func open() -> AppStore {
            AppStore(defaults: defaults, localIndex: LocalIndex(home: home), appInstallations: [:])
        }
        defer { defaults.removeObject(forKey: DockIcon.preferenceKey) }
        let store = open()
        try expect(DockIcon.choices == [.original, .multicolor] && store.dockIcon == .original &&
                   store.dockIcon.overrideImage == nil && store.dockIcon.sidebarImage === ScoreMark.sidebarImage,
                   "Start with the bundled icon and the original sidebar mark")
        store.selectDockIcon(.original)
        try expect(defaults.object(forKey: DockIcon.preferenceKey) == nil, "Reselecting the default must not write")
        store.selectDockIcon(.multicolor)
        let reopened = open()
        try expect(reopened.dockIcon == .multicolor && reopened.dockIcon.overrideImage?.isValid == true &&
                   reopened.dockIcon.sidebarImage === store.dockIcon.sidebarImage &&
                   reopened.colorAgentIcons == store.colorAgentIcons && reopened.colorGroupAvatars == store.colorGroupAvatars,
                   "Restore the selected Dock icon independently of agent and group artwork")
        reopened.selectDockIcon(.original)
        try expect(DockIcon.restored(from: defaults) == .original && reopened.dockIcon.overrideImage == nil &&
                   reopened.dockIcon.sidebarImage === ScoreMark.sidebarImage,
                   "Switching back restores both the application icon and the sidebar")
        defaults.set("retired-icon", forKey: DockIcon.preferenceKey)
        try expect(DockIcon.restored(from: defaults) == .original, "Fall back for an unavailable icon preference")

        for icon in DockIcon.choices {
            let mark = icon.sidebarImage
            try expect(mark.size == NSSize(width: 26, height: 26) && mark.isTemplate == (icon == .original),
                       "Keep both sidebar marks at the original size and tint only the classic mark")
            let sidebar = ImageRenderer(content: Image(nsImage: mark)
                .renderingMode(mark.isTemplate ? .template : .original).environment(\.displayScale, 2))
            sidebar.scale = 2
            guard let logo = sidebar.cgImage, logo.width == 52, logo.height == 52 else {
                throw AppCheckFailure("Missing 2× sidebar mark")
            }
            let sample = NSBitmapImageRep(cgImage: logo)
            let ink = (0..<52).flatMap { x in
                (0..<52).compactMap { y in sample.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) }
            }.filter { $0.alphaComponent > 0.25 }
            try expect((90...400).contains(ink.count) &&
                       ink.contains { $0.saturationComponent > 0.35 } == (icon == .multicolor),
                       "The sidebar must show the selected notes without the white Dock tile")

            let option = ImageRenderer(content: SettingsPickerIcon.dock(icon).environment(\.displayScale, 2))
            option.scale = 2
            guard let image = option.cgImage, image.width == 48, image.height == 48 else {
                throw AppCheckFailure("Missing Dock icon in appearance controls")
            }
            let pixels = NSBitmapImageRep(cgImage: image)
            let columns = (0..<image.width).filter { x in
                (0..<image.height).contains { y in (pixels.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.25 }
            }
            try expect((25...31).contains(columns.count) &&
                       abs((columns.first ?? 0) + (columns.last ?? 0) - (image.width - 1)) <= 3,
                       "Center the transparent notes in each segment without a second tile")
        }
        try dockTile()
    }

    // The test runner has its own icon. Supply the real score at both a fitted
    // system size and its original ICNS size, with a distinct edge to preserve.
    private static func dockTile() throws {
        let side = 128
        let size = CGSize(width: side, height: side)
        let bounds = CGRect(origin: .zero, size: size)
        func raster(_ image: NSImage) throws -> NSBitmapImageRep {
            guard let pixels = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: pixels) else { throw AppCheckFailure("Missing Dock bitmap") }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = context
            image.draw(in: bounds, from: .zero, operation: .copy, fraction: 1)
            return pixels
        }
        for inset: CGFloat in [0, 8] {
            let template = NSImage(size: size, flipped: false) { rect in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                ScoreMark.shared.draw(in: rect.insetBy(dx: inset, dy: inset), context: context,
                                      ink: CGColor(gray: 0.035, alpha: 1), placement: .appIcon)
                return true
            }
            let original = try raster(template)
            let base = NSImage(size: size)
            base.addRepresentation(original)
            guard let colored = DockIcon.multicolorImage(over: base), colored.size == size else {
                throw AppCheckFailure("Missing multicolor Dock icon at the original size")
            }
            let result = try raster(colored)
            var coloredInk = 0
            for y in 0..<side {
                for x in 0..<side {
                    guard let old = original.colorAt(x: x, y: y), let new = result.colorAt(x: x, y: y) else {
                        throw AppCheckFailure("Missing Dock pixel")
                    }
                    try expect(old.alphaComponent == new.alphaComponent, "The Dock silhouette must not move")
                    if !(30..<98).contains(x) || !(20..<108).contains(y) {
                        try expect(old == new, "Keep the original Dock border, corner pixels and shadow")
                    } else if new.saturationComponent > 0.35 {
                        coloredInk += 1
                    }
                }
            }
            try expect(coloredInk > 350, "The sky artwork must actually replace the black notes")
        }
    }

    private static func usageIcons() throws {
        let kinds: [CardIcon.Kind] = [.windows, .breakdown, .rhythm]
        try expect(kinds.map(\.symbolName) == ["gauge.with.needle", "chart.pie", "chart.bar.xaxis"],
                   "Keep the original open dial and pie and the hourly bar chart")
        let side = Int(RailGlyph.side * 2)
        for tint in [Color(red: 0.66, green: 0.4, blue: 1), Color(red: 0.44, green: 0.8, blue: 1)] {
            let icons = HStack(spacing: 0) {
                ForEach(kinds.indices, id: \.self) { CardIcon(kind: kinds[$0], color: tint) }
                // Sample the swatch through the same display color conversion as the symbols.
                tint.frame(width: RailGlyph.side, height: RailGlyph.side)
            }.environment(\.displayScale, 2)
            let renderer = ImageRenderer(content: icons)
            renderer.scale = 2
            guard let image = renderer.cgImage, image.width == (kinds.count + 1) * side else {
                throw AppCheckFailure("Missing usage icons")
            }
            let pixels = NSBitmapImageRep(cgImage: image)
            guard let target = pixels.colorAt(x: kinds.count * side + side / 2, y: side / 2)?.usingColorSpace(.sRGB) else {
                throw AppCheckFailure("Missing client color swatch")
            }
            for index in kinds.indices {
                var outerInk = 0
                for x in 0..<side {
                    for y in 0..<side {
                        guard let c = pixels.colorAt(x: index * side + x, y: y)?.usingColorSpace(.sRGB),
                              c.alphaComponent > 0.85 else { continue }
                        let dx = x - side / 2, dy = y - side / 2
                        if dx * dx + dy * dy > 100 { outerInk += 1 }
                        try expect(abs(c.redComponent - target.redComponent) < 0.02 &&
                                   abs(c.greenComponent - target.greenComponent) < 0.02 &&
                                   abs(c.blueComponent - target.blueComponent) < 0.02,
                                   "Usage icons use the selected client color throughout")
                    }
                }
                try expect(outerInk > 40, "Keep the outlines opaque in the selected client color")
            }
        }
    }

    private static func brandAndMotifs() throws {
        try expect(ScoreDrawing.count == 12, "Keep twelve slots per collection")
        try expect(GroupVector.document?.numberOfPages == GroupVector.Section.allCases.count * ScoreTheme.count,
                   "Each group and member drawing must have its corresponding vector page")
        for scheme in [ColorScheme.light, .dark] {
            for size: CGFloat in [16, 26] { try brandAndMotifs(size: size, scheme: scheme) }
        }
    }

    private static func brandAndMotifs(size: CGFloat, scheme: ColorScheme) throws {
        let count = ScoreDrawing.count
        let collections = ScoreDrawing.Collection.allCases
        let total = count * collections.count
        // A transparent point around each mark catches overflow from rotated artwork.
        let side = Int(size * 2), cell = side + 4
        var logo: [Bool] = [], lineInk: [Int] = [], lineBounds: [[Int]] = []
        for colored in [false, true] {
            let icons = HStack(spacing: 2) {
                Image(nsImage: ScoreMark.sidebarImage).renderingMode(.template).resizable()
                    .frame(width: size, height: size).foregroundStyle(.primary)
                ForEach(0..<total, id: \.self) { i in
                    ScoreGlyph(index: i % count, size: size, collection: collections[i / count])
                }
            }
            .padding(1)
            .environment(\.colorScheme, scheme).environment(\.colorAgentIcons, !colored)
            .environment(\.colorGroupAvatars, colored).environment(\.displayScale, 2)
            let renderer = ImageRenderer(content: icons)
            renderer.scale = 2
            guard let image = renderer.cgImage, image.height == cell, image.width == cell * (1 + total) else {
                throw AppCheckFailure("Missing identity marks at \(size) pt")
            }
            // Measure coverage, not the count of fully opaque pixels. Fine ink can
            // span two antialiased pixels even at 2×. Use premultiplied sRGB so
            // transparent pixels never require an NSColor conversion.
            guard let bitmap = CGContext(data: nil, width: image.width, height: image.height,
                                         bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let bytes = bitmap.data?.assumingMemoryBound(to: UInt8.self) else {
                throw AppCheckFailure("Could not read the identity mark")
            }
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            defer { withExtendedLifetime(bitmap) {} }
            var distinct = Set<[Bool]>()
            for mark in 0...total {
                var ink = 0, tint = 0, shape: [Bool] = []
                var left = cell, right = -1, top = cell, bottom = -1
                for y in 0..<cell {
                    for x in 0..<cell {
                        let p = bytes.advanced(by: 4 * (y * image.width + mark * cell + x))
                        let alpha = Int(p[3])
                        let visible = alpha >= 40
                        ink += alpha
                        shape.append(visible)
                        guard visible else { continue }
                        left = min(left, x)
                        right = max(right, x)
                        top = min(top, y)
                        bottom = max(bottom, y)
                        let spread = max(p[0], p[1], p[2]) - min(p[0], p[1], p[2])
                        if Int(spread) * 16 > alpha { tint += alpha }
                    }
                }
                ink /= 255
                tint /= 255
                if mark == 0 {
                    try expect(ink > (size == 26 ? 70 : 25) && tint == 0, "Keep both Concertino notes untinted")
                    if !colored { logo = shape }
                    else { try expect(shape == logo, "Preserve the complete sidebar logo in both modes") }
                    continue
                }
                let i = mark - 1
                let label = "\(collections[i / count]) \(i % count), \(size) pt, \(scheme), colored=\(colored)"
                try expect(distinct.insert(shape).inserted, "Duplicate motif: \(label)")
                let w = right - left + 1, h = bottom - top + 1
                try expect(min(left, top) >= 2 && max(right, bottom) < cell - 2 &&
                           min(w, h) >= side / 2 && max(w, h) >= side * 3 / 4,
                           "Undersized or clipped motif: \(label), \(left)...\(right), \(top)...\(bottom)")
                if colored {
                    let bounds = [left, right, top, bottom]
                    try expect(zip(bounds, lineBounds[i]).allSatisfy { abs($0 - $1) <= 2 },
                               "The two drawings should share their outer bounds: \(label)")
                    // Pale paper, skin and silver still need identifiable colored
                    // areas. A filled drawing must cover more than its ink outline.
                    let coverage = ink * 2 > lineInk[i] * 3 && ink * 5 > side * side
                    try expect(tint * 6 >= ink && coverage,
                               "Check color and coverage: \(label), \(tint) tinted, \(ink) vs \(lineInk[i]) outline pixels")
                } else {
                    try expect(ink > 70 && ink * 3 < side * side && tint == 0,
                               "Expected an untinted line drawing: \(label), \(ink) pixels")
                    lineInk.append(ink)
                    lineBounds.append([left, right, top, bottom])
                }
            }
        }
    }

    private static func systemIcons() throws {
        let names = [WorkspaceSymbol.search, "clock.arrow.circlepath",
                     NetworkTab.symbol, "person.2", "bubble.left.and.bubble.right", SettingsTab.general.symbol]
        for scheme in [ColorScheme.light, .dark] {
            func render(_ colored: Bool) throws -> Data {
                let strip = HStack(spacing: 0) {
                    ForEach(names, id: \.self) { RailGlyph(icon: .symbol($0)) }
                    ProjectFolderGlyph()
                    ProjectFolderGlyph(open: true)
                    TimeGlyph()
                    ForEach(CardIcon.Kind.allCases, id: \.self) { CardIcon(kind: $0, color: .primary) }
                }
                .environment(\.colorAgentIcons, colored)
                .environment(\.colorScheme, scheme).environment(\.displayScale, 2)
                let renderer = ImageRenderer(content: strip)
                renderer.scale = 2
                guard let image = renderer.cgImage, let bytes = image.dataProvider?.data else {
                    throw AppCheckFailure("Missing system icons")
                }
                let count = names.count + 3 + CardIcon.Kind.allCases.count
                try expect(image.width == count * 36 && image.height == 36, "Keep system icons on the 18 pt grid")
                return bytes as Data
            }
            try expect(try render(false) == render(true), "Changing agent colors must not recolor navigation or tools")
        }
    }

    private static func agentIcons(colored: Bool) throws -> [Int] {
        var outlines: [Int] = []
        try expect(WorkspaceSymbol.side == RailGlyph.side &&
                   WorkspaceSymbol.artwork(antigravity: false, in: RailGlyph.side) == AgentIcon.Size.standard.rawValue + 1 &&
                   WorkspaceSymbol.artwork(antigravity: true, in: RailGlyph.side) == AgentIcon.Size.rail.rawValue + 1,
                   "Use the same optical inset on Mac and iPhone for each original SVG")
        let marks = Agent.allCases
        let side = Int(RailGlyph.side * 2)
        for scheme in [ColorScheme.light, .dark] {
            let icons = HStack(spacing: 0) {
                ForEach(marks, id: \.self) { RailGlyph(icon: .agent($0)) }
            }.environment(\.colorScheme, scheme).environment(\.displayScale, 2)
                .environment(\.colorAgentIcons, colored)
            let renderer = ImageRenderer(content: icons)
            renderer.scale = 2
            guard let image = renderer.cgImage else { throw AppCheckFailure("Missing sidebar agent icons") }
            let pixels = NSBitmapImageRep(cgImage: image)
            try expect(image.width == side * marks.count && image.height == side, "Share the same header column")
            for index in marks.indices {
                // Equal bounds can still conceal different amounts of ink.
                var first = side, last = -1, top = side, bottom = -1
                var area: CGFloat = 0, peak: CGFloat = 0
                var primary = true
                var tinted = 0
                var leading = [Int](repeating: side, count: side)
                var trailing = [Int](repeating: -1, count: side)
                for x in 0..<side {
                    for y in 0..<side {
                        guard let color = pixels.colorAt(x: index * side + x, y: y)?.usingColorSpace(.sRGB) else {
                            throw AppCheckFailure("Missing agent icon pixel")
                        }
                        area += color.alphaComponent
                        peak = max(peak, color.alphaComponent)
                        if color.alphaComponent > 0.5 {
                            leading[y] = min(leading[y], x)
                            trailing[y] = max(trailing[y], x)
                            first = min(first, x)
                            last = max(last, x)
                            top = min(top, y)
                            bottom = max(bottom, y)
                        }
                        if color.alphaComponent > 0.75 {
                            if color.saturationComponent > 0.25 { tinted += 1 }
                            primary = primary && (scheme == .light ? color.brightnessComponent < 0.2
                                                                  : color.brightnessComponent > 0.8)
                        }
                    }
                }
                let mark = marks[index]
                try expect((27...31).contains(last - first + 1) && (24...31).contains(bottom - top + 1)
                           && abs(first + last + 1 - side) <= 2 && abs(top + bottom + 1 - side) <= 2,
                           "Center the visible agent artwork at a consistent size: \(mark), colored=\(colored), \(first)...\(last), \(top)...\(bottom)")
                // At the antialiased top and bottom edges an empty row has zero span.
                outlines += zip(leading, trailing).map { max(0, $1 - $0 + 1) }
                if colored {
                    try expect(tinted > 120, "Missing brand colors on \(mark) (\(tinted) pixels)")
                } else {
                    try expect(primary && tinted == 0 && peak > 0.8 && (175...330).contains(area),
                               "Keep a balanced, single-color agent mark: \(mark) (\(area) pixels)")
                }
            }
        }
        return outlines
    }

    // The collapsed divider used to cross the native traffic lights at x = 54 pt.
    // Render at a known scale so the test also catches a divider or card edge wider than one pixel.
    private static func windowSurfaces() throws {
        for scheme in [ColorScheme.light, .dark] {
            let rail = DesignTokens.railCompactWidth
            let sample = VStack(spacing: 0) {
                LibraryPanes(railWidth: rail, headerHeight: 40) { Color.clear } header: { Color.clear } detail: { Color.clear }
                    .frame(height: 100)
                SectionCard(padding: 0) { Color.clear.frame(height: 60) }
                    .padding(10)
                    .background(Surface.canvas)
            }
            .frame(width: 300)
            .environment(\.colorScheme, scheme)
            .environment(\.displayScale, 2)
            let renderer = ImageRenderer(content: sample)
            renderer.scale = 2
            guard let image = renderer.cgImage else { throw AppCheckFailure("Missing library surface image") }
            let bitmap = NSBitmapImageRep(cgImage: image)
            func color(_ x: Int, _ y: Int) throws -> NSColor {
                guard let rgb = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                    throw AppCheckFailure("Missing surface pixel")
                }
                return rgb
            }
            let x = Int(rail * 2)
            let canvas = try color(20, 40)
            try expect(canvas.alphaComponent == 1 && (scheme == .light ? canvas.redComponent > 0.99 : canvas.redComponent < 0.2),
                       "The main window needs an opaque canvas matching the selected appearance")
            try expect(try (x - 1...x + 1).allSatisfy { try color($0, 40) == canvas } &&
                       color(x - 1, 130) == canvas && color(x + 1, 130) == canvas && color(x, 130) != canvas,
                       "Use one title bar color and start the one-pixel sidebar divider below the controls")
            let divider = try color(x, 130)
            try expect(try [0, x - 1, x, x + 1, bitmap.pixelsWide - 1].allSatisfy {
                try color($0, 80) == divider && color($0, 79) == canvas &&
                color($0, 81) == ($0 == x ? divider : canvas)
            }, "The title bar rule must reach both window edges without a gap or double stroke at the junction")
            let edge = try color(20, 280)
            let inside = try color(280, 280)
            let expected = [canvas, edge, inside, inside, edge, canvas]
            let horizontal = try [19, 20, 21, 578, 579, 580].map { try color($0, 280) }
            let vertical = try [219, 220, 221, 338, 339, 340].map { try color(280, $0) }
            try expect(edge != inside && horizontal == expected && vertical == expected,
                       "Keep all four card edges one pixel wide, with a flat fill and no outside shadow")
            if scheme == .light {
                try expect(inside == canvas && abs(edge.redComponent - edge.greenComponent) < 0.01 &&
                           abs(edge.blueComponent - edge.greenComponent) < 0.01,
                           "White cards need a neutral outline without an accent wash")
            }
        }
    }

    private static func pageColors() throws {
        for scheme in [ColorScheme.light, .dark] {
            let dark = scheme == .dark
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            for colored in [false, true] {
                let widths = [DesignTokens.railCompactWidth, DesignTokens.railExpandedWidth]
                let samples = dark ? [0x1C1C1A, 0x393833, 0x262623] : [0xFFFDF7, 0xEBE7DD, 0xFFFBF2]
                let screen = HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        ForEach(widths, id: \.self) { width in
                            LibraryPanes(railWidth: width, headerHeight: 40) {
                                Color.clear
                            } header: { Color.clear } detail: { Color.clear }
                            .frame(width: 300, height: 100)
                        }
                    }
                    Rectangle().fill(Surface.sheet).frame(width: 50)
                    // Reference chips pass through the same display profile as the window.
                    ForEach(samples, id: \.self) { rgb in
                        Color(.sRGB, red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255,
                              blue: Double(rgb & 255) / 255).frame(width: 10)
                    }
                    SectionCard(padding: 10) { CardSurface(nested: true).frame(height: 40) }
                        .frame(width: 50)
                        .background(Surface.page)
                    FieldSurface.sidebarSearch.frame(width: 40, height: 30)
                    Rectangle().fill(Surface.row(true, false)).frame(width: 10)
                    FieldSurface().frame(width: 40, height: 30)
                    Rectangle().fill(PagePalette.color(.field, dark: dark)).frame(width: 10)
                    ProfileAccentRow(agent: .codex, accent: .constant(ProfileAccent()), editingPalette: .constant(nil))
                        .frame(width: 376)
                    Rectangle().fill(PagePalette.color(.track, dark: dark)).frame(width: 10)
                }
                .frame(height: 200)
                .environment(\.displayScale, 1)
                .environment(\.pageIvory, true).environment(\.colorScheme, scheme)
                .environment(\.colorAgentIcons, colored)
                let renderer = ImageRenderer(content: screen)
                renderer.scale = 1
                guard let image = renderer.cgImage else { throw AppCheckFailure("Missing page colors") }
                let pixels = NSBitmapImageRep(cgImage: image)
                guard let page = pixels.colorAt(x: 355, y: 75), let rule = pixels.colorAt(x: 365, y: 75),
                      let panel = pixels.colorAt(x: 375, y: 75) else { throw AppCheckFailure("Missing ivory color samples") }
                try expect([page, rule, panel].allSatisfy { $0.alphaComponent == 1 }, "Ivory colors must be opaque")
                for (index, width) in widths.enumerated() {
                    let boundary = Int(width)
                    for y in [20, 39, 40, 41, 75] {
                        for x in [0, boundary - 1, boundary, boundary + 1, 299] {
                            let divider = y == 40 || (y > 40 && x == boundary)
                            try expect(pixels.colorAt(x: x, y: index * 100 + y) == (divider ? rule : page),
                                       "Ivory panes and title bar must share one canvas with aligned rules at \(x), \(y)")
                        }
                    }
                }
                // Cross the outer card and its inset project tile through their straight edges.
                let edges = [380, 390, 419, 429]
                try expect((380..<430).allSatisfy { x in
                    guard let color = pixels.colorAt(x: x, y: 100) else { return false }
                    return edges.contains(x) ? color != page : color == page
                }, "Ivory section and project cards must match the page except for one-pixel outlines")
                try expect(pixels.colorAt(x: 320, y: 75) == panel, "Keep the ivory sheet color independent of cards")
                guard let search = pixels.colorAt(x: 450, y: 100),
                      let field = pixels.colorAt(x: 500, y: 100) else {
                    throw AppCheckFailure("Missing search and field samples")
                }
                guard let selected = pixels.colorAt(x: 475, y: 100) else {
                    throw AppCheckFailure("Missing sidebar selection sample")
                }
                for channel in [\NSColor.redComponent, \NSColor.greenComponent, \NSColor.blueComponent] {
                    let midpoint = (page[keyPath: channel] + selected[keyPath: channel]) / 2
                    try expect(abs(search[keyPath: channel] - midpoint) < 2.0 / 255,
                               "The ivory search field should sit halfway between the rail and selection")
                }
                try expect(field == pixels.colorAt(x: 525, y: 100) && field != search,
                           "Keep other ivory text fields unchanged")
                // Sample inside the rounded end, beyond the last editable digit.
                let hexFill = pixels.colorAt(x: pixels.pixelsWide - 14, y: 100)
                let track = pixels.colorAt(x: pixels.pixelsWide - 5, y: 100)
                try expect(hexFill == (dark ? field : track) && track != nil,
                           "Match the light ivory color wells to the appearance controls and preserve dark fields")
                let menu = Surface.cardColor(for: appearance, ivory: true)
                try expect(menu == NSColor(PagePalette.color(.panel, dark: dark)), "Keep sheets and menus on the same paper")
            }
        }
    }

    private static func layout(_ defaults: UserDefaults) throws {
        for y: CGFloat in [18, 20, 22.5, 24, 26] {
            try expect(DetailLayout.titleBarHeight(controlsCenterY: y, fullScreen: false) == y * 2,
                       "Window controls should sit halfway between the top edge and divider")
        }
        try expect(DetailLayout.titleBarHeight(controlsCenterY: 0, fullScreen: false) == 40 &&
                   DetailLayout.titleBarHeight(controlsCenterY: 24, fullScreen: true) == 40,
                   "Hidden native controls must leave a usable title bar")
        let open = LibraryColumns(windowWidth: 1080, rail: DesignTokens.railExpandedWidth, pixel: 0.5)
        let toggle = open.toggleLeading
        let backStart = open.titleLeading(back: true, toggleLeading: toggle)
        try expect(backStart + DesignTokens.iconButtonSize / 2 == DetailLayout.pageInset + 4 &&
                   backStart + DesignTokens.iconButtonSize == DetailLayout.pageInset + DesignTokens.cardPadding + 4 &&
                   open.titleLeading(back: false, toggleLeading: toggle) == DetailLayout.pageInset,
                   "Inset the back arrow and breadcrumb together, leaving single page titles on the grid")
        for window: CGFloat in [780, 970, 1728, 2560] {
            for rail in [DesignTokens.railCompactWidth, 78.2, 110.7, 163, DesignTokens.railExpandedWidth] {
                let columns = LibraryColumns(windowWidth: window, rail: rail, pixel: 0.5)
                let x = columns.toggleLeading
                let origin = columns.railWidth + 0.5
                let end = x + DesignTokens.iconButtonSize
                try expect(x >= 84 &&
                           origin + columns.titleLeading(back: true, toggleLeading: x) >= end + 8 &&
                           origin + columns.titleLeading(back: false, toggleLeading: x) >= end + 12,
                           "Keep the toggle clear of the mark, window controls, back button and title")
            }
        }
        let standalone: [AppLanguage: String] = [
            .english: "Standalone", .simplifiedChinese: "独立会话",
            .traditionalChinese: "獨立對話", .japanese: "独立セッション"
        ]
        for language in AppLanguage.allCases {
            let expanded = NSHostingView(rootView: SidebarFooter(compact: false) {}
                .environment(\.appLanguage, language)).fittingSize
            let compact = NSHostingView(rootView: SidebarFooter(compact: true) {}
                .environment(\.appLanguage, language)).fittingSize
            try expect(expanded.width <= DesignTokens.railExpandedWidth && expanded.height <= 50 &&
                       compact.width == DesignTokens.iconButtonSize && compact.height == 2 * DesignTokens.iconButtonSize + 8 + 11,
                       "Settings and Quit must stack with identical icon buttons in \(language)")
            try expect(language.text(Route.chats.sectionTitle) == standalone[language],
                       "Make projectless sessions explicit in every supported language")
        }
        var prefs = WorkspacePreferences.load(from: defaults)
        try expect(prefs.recordedApps.isEmpty && !prefs.recordAllApps && prefs.networkEnabled && prefs.showNetworkMenu,
                   "Fresh workspaces offer Network without opting into any time recording")
        try expect(SettingsTab.allCases == [.general, .appearance, .sources, .network],
                   "Keep Network settings available independently of the sidebar")
        let libraries: [[Agent]] = [[], [.codex], [.antigravity], Agent.allCases]
        for agents in libraries {
            for projects in [false, true] where !projects || !agents.isEmpty {
                let layout = WorkspaceLayout(preferences: prefs, agents: agents, hasProjects: projects, hasServers: false)
                try expect(layout.agents(on: .sidebar) == agents && layout.shows(.projects, on: .sidebar) == projects &&
                           layout.shows(.chats, on: .sidebar) == !agents.isEmpty &&
                           layout.shows(.groups, on: .sidebar) == !agents.isEmpty &&
                           layout.shows(.insights, on: .sidebar) && layout.hasEntry(for: .insights),
                           "Show only discovered clients and usable lists, keeping Insights available on a new Mac")
                try expect(SessionCommand.messages.available(in: layout) == !agents.isEmpty &&
                           SessionCommand.titles.available(in: layout) == !agents.isEmpty && SessionCommand.link.available(in: layout),
                           "Search requires a session source, while opening links is always possible")
                try expect(Agent.allCases.allSatisfy { layout.hasEntry(for: .profile($0)) == agents.contains($0) },
                           "Sidebar and route availability must agree on detected clients")
            }
        }
        var timeOnly = WorkspacePreferences()
        timeOnly.disabledAgents = Set(Agent.allCases)
        timeOnly.recordedApps = [.antigravity, .muse, .gemini]
        let timeLayout = WorkspaceLayout(preferences: timeOnly, agents: [], hasProjects: false, hasServers: false)
        try expect(timeOnly.enabledAgents.isEmpty && timeLayout.agents(on: .sidebar).isEmpty &&
                   timeLayout.hasEntry(for: .insights) && !timeLayout.hasEntry(for: .profile(.antigravity)),
                   "Time and Sessions must be independent, even for the same app")

        prefs.disabledAgents = [.antigravity]
        prefs.recordedApps = [.chatGPT]
        prefs.vpn = VPNPreferences(source: .mihomo, socket: "/tmp/example.sock")
        prefs.keepTrafficHistory = false
        for enabled in [false, true] {
            prefs.networkEnabled = enabled
            prefs.save(in: defaults)
            let restored = WorkspacePreferences.load(from: defaults)
            guard let data = defaults.data(forKey: "workspace.v1"),
                  let saved = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw AppCheckFailure("Missing saved workspace settings")
            }
            let visibility = saved["visibility"] as? [String: Bool]
            try expect((visibility?["sidebar.network"] ?? true) == enabled && (visibility?["menu.network"] ?? true) == enabled,
                       "Both legacy entry points must read the same setting after a downgrade")
            try expect(restored == prefs && restored.networkEnabled == enabled && restored.showNetworkMenu == enabled &&
                       restored.vpn.customPath == "/tmp/example.sock" && restored.enabledAgents == [.codex] &&
                       restored.recordedApps == [.chatGPT] && !restored.keepTrafficHistory,
                       "Network visibility must persist independently of access, recording and VPN settings")
            for servers in [false, true] {
                let layout = WorkspaceLayout(preferences: restored, agents: [], hasProjects: false, hasServers: servers)
                try expect(layout.shows(.network, on: .sidebar) == enabled && layout.shows(.network, on: .menu) == enabled &&
                           layout.hasEntry(for: .network) == enabled && !layout.shows(.insights, on: .menu) &&
                           layout.hasEntry(for: .insights),
                           "Network visibility in Tools and the menu must agree with or without saved servers")
            }
        }
        prefs.vpn.socket = "https://local.example/?token=fake"
        prefs.save(in: defaults)
        try expect(WorkspacePreferences.load(from: defaults).vpn.socket.isEmpty, "An invalid controller URL was persisted")
        WorkspacePreferences().save(in: defaults)
    }

    private static func recoverPreferences(_ defaults: UserDefaults) throws {
        var prefs = WorkspacePreferences()
        prefs.disabledAgents = [.antigravity]
        prefs.recordedApps = [.chatGPT]
        prefs.vpn.source = .system
        prefs.networkEnabled = false
        let data = try JSONEncoder().encode(prefs)
        let original = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        func loading(_ edit: (inout [String: Any]) -> Void) throws -> WorkspacePreferences {
            var fields = original
            edit(&fields)
            defaults.set(try JSONSerialization.data(withJSONObject: fields), forKey: "workspace.v1")
            return WorkspacePreferences.load(from: defaults)
        }
        let legacy = try loading {
            $0["visibility"] = ["sidebar.appActivity": true, "overview.insights": true, "sidebar.insights": false,
                                "sidebar.groups": false, "sidebar.projects": false, "sidebar.chats": false,
                                "sidebar.agent.codex": false, "overview.appActivity": false,
                                "overview.handoffs": true, "overview.linked": false, "overview.network": false]
        }
        let upgraded = WorkspaceLayout(preferences: legacy, agents: [.codex], hasProjects: true, hasServers: false)
        try expect(legacy.recordedApps == prefs.recordedApps && legacy.disabledAgents == prefs.disabledAgents &&
                   upgraded.agents(on: .sidebar) == [.codex] && upgraded.shows(.insights, on: .sidebar) &&
                   upgraded.shows(.groups, on: .sidebar) && upgraded.shows(.projects, on: .sidebar) &&
                   upgraded.shows(.chats, on: .sidebar) && upgraded.hasEntry(for: .network) &&
                   SessionCommand.titles.available(in: upgraded) && SessionCommand.messages.available(in: upgraded),
                   "Retired visibility choices cannot hide fixed tools or change recording and source permissions")

        let migrations: [([String: Bool], Bool)] = [
            ([:], true),
            (["menu.network": false], false),
            (["sidebar.network": true, "menu.network": false], true),
            (["sidebar.network": false, "menu.network": true], false),
            (["sidebar.network": false, "sidebar.network.IP": true], false),
            (["sidebar.network.IP": false, "sidebar.network.VPN": false, "sidebar.network.VPS": false,
              "overview.network.VPS": true], false),
            (["sidebar.network.IP": false, "sidebar.network.VPN": false, "sidebar.network.VPS": true], true),
            (["sidebar.network.IP": false, "sidebar.network.VPN": false], false),
            (["sidebar.network.IP": false], true),
            (["sidebar.network.VPN": false], true)
        ]
        for (choices, expected) in migrations {
            let migrated = try loading {
                $0["visibility"] = choices
                $0["menuShortcuts"] = ["vps", "ip", "vpn"]
            }
            var expectedPreferences = prefs
            expectedPreferences.networkEnabled = expected
            try expect(migrated == expectedPreferences && migrated.networkEnabled == expected &&
                       migrated.showNetworkMenu == expected,
                       "Migrate Network without altering VPN or tracking choices: \(choices)")
            migrated.save(in: defaults)
            try expect(WorkspacePreferences.load(from: defaults) == migrated, "Network migration must survive relaunch")
        }
        let newer = try loading {
            $0["recordedApps"] = [PersonalApp.chatGPT.rawValue, "future.app"]
            $0["disabledAgents"] = ["antigravity", "future-agent"]
        }
        try expect(newer == prefs, "An unknown source changed existing scan or recording choices")
        let missing = try loading { $0["visibility"] = nil }
        try expect(missing.enabledAgents == [.codex] && missing.recordedApps == [.chatGPT] &&
                   missing.vpn.source == .system && missing.networkEnabled, "Missing layout reset source permissions")
        let malformed = try loading { $0["visibility"] = ["sidebar.network": "broken"] }
        try expect(malformed == missing, "Malformed legacy layout data must not alter permissions or VPN settings")
        let invalid = try loading { $0["vpn"] = ["source": "unknown"] }
        try expect(invalid == prefs, "An invalid VPN source enabled automatic detection or unrelated scans")
        let damaged = try loading { $0["disabledAgents"] = 1; $0["recordedApps"] = false }
        try expect(damaged.enabledAgents.isEmpty && damaged.recordedApps.isEmpty && damaged.vpn.source == .system,
                   "Invalid access settings allowed a data source")
        defaults.set(Data("broken".utf8), forKey: "workspace.v1")
        let corrupt = WorkspacePreferences.load(from: defaults)
        try expect(corrupt.enabledAgents.isEmpty && corrupt.recordedApps.isEmpty && corrupt.vpn.source == .system,
                   "Unreadable saved preferences must not enable scans")
        defaults.removeObject(forKey: "workspace.v1")
        try expect(WorkspacePreferences.load(from: defaults) == WorkspacePreferences(),
                   "A new installation should retain its defaults")
    }

    private static func navigation(_ home: URL, _ defaults: UserDefaults) throws {
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home), appInstallations: [:])
        try expect(store.homeRoute == .insights && store.route == .insights && store.insightTab == .timeline,
                   "A Mac without clients or time sources should open the timeline")
        var detected = Profile()
        detected.available = true
        var snapshot = Library()
        snapshot.profiles[.antigravity] = detected
        store.applyScannedLibrary(snapshot)
        try expect(store.homeRoute == .profile(.antigravity) && store.route == store.homeRoute,
                   "The automatic homepage should follow discovery of the first client")
        store.select(.insights)
        snapshot.profiles[.codex] = detected
        store.applyScannedLibrary(snapshot)
        try expect(store.homeRoute == .profile(.codex) && store.route == .insights,
                   "Client discovery cannot replace an explicit selection")
        store.openHome()
        try expect(store.route == .profile(.codex) && store.routeHistory.isEmpty,
                   "Home prefers Codex when both clients are available")

        store.openVPS()
        try expect(store.networkTab == .proxy && store.revealVPS, "Server links should scroll to the VPS card in Proxy")
        store.openNetwork(.ip)
        try expect(!store.revealVPS, "Switching to IP cancels a pending scroll")
        store.openVPS()
        store.select(.insights, recordHistory: true)
        try expect(!store.revealVPS, "Leaving Network cancels a pending scroll")
        try expect(store.routeHistory == [.profile(.codex), .network], "Record both destinations before hiding Network")
        store.workspace.networkEnabled = false
        try expect(store.route == .insights && store.routeHistory == [.profile(.codex)],
                   "Network must leave the back stack without disturbing an unrelated page")
        store.back()
        store.select(.network, recordHistory: true)
        store.openVPS()
        try expect(store.route == .profile(.codex) && store.routeHistory.isEmpty && !store.revealVPS,
                   "Back and stale selections cannot reopen a hidden tool")
        store.workspace.networkEnabled = true
        store.openNetwork(.ip)
        try expect(store.route == .network && store.networkTab == .ip, "Restoring Network should restore navigation")
        store.workspace.networkEnabled = false
        try expect(store.route == store.homeRoute && store.routeHistory.isEmpty,
                   "Hiding the current tool should return to the preferred client")
        store.workspace.networkEnabled = true

        let session = Session(agent: .codex, uuid: UUID().uuidString.lowercased(), title: "Review", roots: [],
                              updated: Date(), archived: false, isChild: false, isSideChat: false, projectID: nil,
                              sourceFile: URL(fileURLWithPath: "/dev/null"))
        snapshot.sessions = [session]
        var remaining = snapshot
        remaining.profiles[.codex] = nil
        for removed in [false, true] {
            store.applyScannedLibrary(snapshot)
            store.select(.profile(.codex))
            store.show(session, fromProfile: true)
            store.applyScannedLibrary(remaining)
            store.applyLayout(store.layout(hasServers: false))
            try expect(store.trail == [session.id], "A missing profile interrupted an open conversation")
            if removed {
                var empty = remaining
                empty.sessions = []
                store.applyScannedLibrary(empty)
            } else {
                store.back()
            }
            try expect(store.route == .profile(.antigravity) && store.trail.isEmpty,
                       "Leaving a conversation must not reopen an unavailable profile")
        }
    }

    private static func agentSelection(_ home: URL, _ defaults: UserDefaults) async throws {
        let index = LocalIndex(home: home)
        defaults.set("invalid", forKey: "activityChartStyle")
        let store = AppStore(defaults: defaults, localIndex: index)
        try expect(store.activityChartStyle == .score, "Unsupported chart preference must fall back to sheet music")
        store.activityChartStyle = .grid
        try expect(!store.colorAgentIcons, "New workspaces must use monochrome client icons")
        store.colorAgentIcons = true
        try expect(!store.appActivity.observing && store.workspace.recordedApps.isEmpty, "Recording must be opt-in")
        store.applyScannedLibrary(await index.scan())
        try expect(store.detectedAgents.isEmpty, "Missing data was treated as an installed agent")
        let emptyRevision = store.libraryRevision
        store.refreshMenuQuotas(store.detectedAgents)
        try expect(!store.loading && store.libraryRevision == emptyRevision && !store.refreshingCodexQuota &&
                   !store.refreshingGeminiQuota, "An empty menu started a scan or queried an absent provider")
        var library = Library()
        var codex = Profile()
        codex.available = true
        codex.events = [UsageEvent(date: library.refreshed, tokens: 17, requestID: nil)]
        library.profiles = [.codex: codex, .antigravity: Profile()]
        store.applyScannedLibrary(library)
        try expect(store.detectedAgents == [.codex] && !store.canCollaborate && store.combinedUsage.week.count == 17 &&
                   !store.combinedUsage.partial, "An absent provider made complete single-agent usage look partial")
        let revision = store.libraryRevision, now = Date()
        let report = CodexQuotaReport(reply: ["rateLimits": ["primary": ["windowDurationMins": 300, "usedPercent": 23]]],
                                      observed: now)!
        store.acceptQuotaReport(report)
        try expect(store.readings(for: .codex, at: now).first?.remainingPercent == 77 &&
                   store.libraryRevision == revision && !store.loading && store.combinedUsage.week.count == 17,
                   "Refreshing a quota rebuilt session history or discarded usage")
        var newer = library
        let cleared = CodexQuotaReport(reply: ["rateLimits": ["primary": NSNull(), "secondary": NSNull()]],
                                       observed: now.addingTimeInterval(1))!
        cleared.apply(to: &newer)
        store.applyScannedLibrary(newer)
        try expect(store.readings(for: .codex, at: now.addingTimeInterval(2)).isEmpty,
                   "An old menu reading overrode a newer quota reset")
        let cache = home.appendingPathComponent("usage.plist")
        store.combinedUsage.save(at: cache)
        try expect(CombinedUsage.saved(at: cache, allowed: [.codex])?.week.count == 17 &&
                   CombinedUsage.saved(at: cache, allowed: [.antigravity]) == nil,
                   "A cached preview leaked a disabled source")
        let saved = try Data(contentsOf: cache)
        var edited = try PropertyListSerialization.propertyList(from: saved, options: [], format: nil) as! [String: Any]
        var agents = edited["entries"] as! [[String: Any]]
        var days = agents[0]["intervals"] as! [[String: Any]]
        days[0]["usage"] = ["count": Int.max, "incomplete": false]
        agents[0]["intervals"] = days
        edited["entries"] = agents
        try PropertyListSerialization.data(fromPropertyList: edited, format: .binary, options: 0).write(to: cache)
        try expect(CombinedUsage.saved(at: cache) == nil, "A corrupt day must invalidate the preview before weekly addition")
        try saved.write(to: cache)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex/sessions"), withIntermediateDirectories: true)
        store.select(.profile(.codex))
        store.workspace.disabledAgents.insert(.codex)
        store.workspace.disabledAgents.remove(.codex)
        store.workspace.disabledAgents = Set(Agent.allCases)
        try await settle(store)
        try expect(store.route == .insights && store.library.profiles.isEmpty && store.detectedAgents.isEmpty &&
                   store.combinedUsage.entries.isEmpty, "An obsolete scan returned after the source was disabled")
        let reopened = AppStore(defaults: defaults, localIndex: index)
        try expect(reopened.colorAgentIcons, "An explicit client color choice must survive a relaunch")
        reopened.colorAgentIcons = false
        try expect(!defaults.bool(forKey: WorkspaceSymbol.colorKey), "The workspace should save a return to monochrome")
        try expect(reopened.activityChartStyle == .grid, "The chart style selected in Settings must survive a relaunch")
        try expect(reopened.workspace.enabledAgents.isEmpty && !reopened.appActivity.observing,
                   "Disabled sources were enabled on relaunch")
        store.workspace.disabledAgents.remove(.codex)
        try await settle(store)
        try expect(store.detectedAgents == [.codex] && store.library.profiles[.antigravity] == nil,
                   "A source could not be re-enabled independently")
        store.refreshLocalRecords(ifOlderThan: 45)
        try expect(!store.loading, "A recent snapshot caused a redundant background scan")
        for age: TimeInterval in [0, 45] {
            store.applyScannedLibrary(Library(refreshed: Date().addingTimeInterval(3600)))
            store.refreshLocalRecords(ifOlderThan: age)
            try expect(store.loading, "Rolling the system clock back prevented a refresh")
            try await settle(store)
        }
        var scans = 0
        let monitor = store.$library.dropFirst().sink { _ in scans += 1 }
        defer { monitor.cancel() }
        store.refreshLocalRecords()
        store.refreshLocalRecords(ifOlderThan: 45)
        for _ in 0..<4 { store.refreshFromUserAction(quotas: []) }
        try await settle(store)
        try expect(scans == 2, "Refresh requests during a scan should trigger one follow-up scan")
    }

    private static func settle(_ store: AppStore) async throws {
        for _ in 0..<300 {
            if store.ready && !store.loading { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw AppCheckFailure("Source selection never finished")
    }

    private static func foreground(_ defaults: UserDefaults) throws {
        try expect(PersonalApp.host("com.openai.codex") == .chatGPT &&
                   PersonalApp.host("com.openai.chat") == .chatGPT &&
                   PersonalApp.host("com.openai.chat.helper") == nil, "ChatGPT hosts share a single Time row")
        for language in AppLanguage.allCases {
            for seconds: TimeInterval in [0, 3, 119, 3600, 7253, 259_375] {
                let label = language.compactDuration(seconds)
                try expect(String(label.characters) == language.duration(seconds, compact: true)
                           && label.runs.contains { $0.measurement == .unit }
                           && label.runs.contains { $0.measurement == .value },
                           "The chart total lost the local time unit or changed its value")
            }
            for compact in [false, true] {
                try expect(language.duration(7253, compact: compact) == language.duration(7260, compact: compact),
                           "A reading over an hour must round to minutes and omit seconds")
            }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let midnight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13))!
        var counter = ForegroundCounter()
        func move(_ app: PersonalApp?, _ seconds: Double, _ event: Bool) {
            counter.move(to: app, at: midnight.addingTimeInterval(seconds), activation: event, calendar: calendar)
        }
        move(.muse, -15, true)
        move(.muse, -10, true)
        move(.gemini, 12, true)
        move(nil, 22, false)             // Display sleeps.
        move(.gemini, 3600, false)       // Wake with the same app in front.
        move(nil, 3605, true)
        try expect(counter.history[.muse]?[20261212] == AppActivityDay(seconds: 15, switches: 1) &&
                   counter.history[.muse]?[20261213] == AppActivityDay(seconds: 12, switches: 0) &&
                   counter.history[.gemini]?[20261213] == AppActivityDay(seconds: 15, switches: 1),
                   "Daily totals counted a duplicate activation, midnight, a wake, or sleeping time")
        move(.muse, 3610, false)
        move(nil, 7210, false)
        try expect(counter.history[.muse]?[20261213]?.seconds == 12, "A clock jump was billed as foreground time")
        let hourEnd = midnight.addingTimeInterval(3 * 3600)
        counter.trim(at: hourEnd, calendar: calendar)
        let hours = AppActivityPeriod(counter.recent, enabled: [.muse, .gemini], range: .hours, now: hourEnd, calendar: calendar)
        try expect(hours.dates.count == 30 && hours.dates[0] == midnight.addingTimeInterval(-7200) &&
                   hours.total(.muse) == AppActivityDay(seconds: 27, switches: 1) &&
                   hours.total(on: midnight) == AppActivityDay(seconds: 22, switches: 1) &&
                   hours.total() == AppActivityDay(seconds: 42, switches: 2),
                   "Ten-minute bars lost or repeated a switch, midnight boundary or suspended interval")
        let localClock = Calendar.current.date(bySettingHour: 14, minute: 2, second: 0, of: midnight)!
        try expect(AppLanguage.allCases.allSatisfy { $0.timeTick(localClock) == "14:02" },
                   "Time axis dropped a leading zero or the afternoon hour")
        let point = ForegroundCounter.minute(midnight)
        var minuteCounter = ForegroundCounter()
        minuteCounter.move(to: .muse, at: midnight.addingTimeInterval(49), activation: true, calendar: calendar)
        minuteCounter.move(to: nil, at: midnight.addingTimeInterval(64), activation: true, calendar: calendar)
        let end = midnight.addingTimeInterval(301 * 60 + 28)
        minuteCounter.recent[.gemini] = [point + 300: .init(seconds: 7), point + 301: .init(seconds: 12)]
        minuteCounter.trim(at: end, calendar: calendar)
        let recent = AppActivityPeriod(minuteCounter.recent, enabled: [.muse, .gemini], range: .hours, now: end, calendar: calendar)
        try expect(minuteCounter.recent[.muse]?[point] == nil &&
                   recent.total(.muse) == .init(seconds: 4) && recent.total(.gemini) == .init(seconds: 7) &&
                   recent.end == midnight.addingTimeInterval(301 * 60),
                   "The 5-hour view must exclude an expired minute and an incomplete minute")
        counter.trim(at: calendar.date(byAdding: .day, value: 29, to: midnight)!, calendar: calendar)
        try expect(counter.history[.muse]?[20261212] == nil && counter.history[.muse]?[20261213] != nil,
                   "Retention must use 30 calendar days across the year boundary")
        try expect(counter.recent.isEmpty, "Minute records survived past the five-hour window")
        let recordedAt = Date()
        let now = AppActivityDay.key(recordedAt, calendar: .current)
        let lastMinute = ForegroundCounter.minute(recordedAt) - 1
        let saved: ForegroundCounter.History = [.gemini: [now: AppActivityDay(seconds: 15, switches: 1)]]
        let minuteHistory: ForegroundCounter.History = [.gemini: [lastMinute: .init(seconds: 15)]]
        var damagedMinutes = minuteHistory
        damagedMinutes[.muse] = [lastMinute: .init(seconds: 90)]
        defaults.set(try JSONEncoder().encode(damagedMinutes), forKey: "personalAppMinutes.v1")
        var damaged = saved
        damaged[.muse] = [now: .init(seconds: -80, switches: 4)]
        damaged[.chatGPT] = [now: .init(seconds: 15, switches: Int.max)]
        damaged[.antigravity] = [now: .init(seconds: 1e80)]
        defaults.set(try JSONEncoder().encode(damaged), forKey: "personalAppActivity.v1")
        let monitor = AppActivityMonitor(defaults: defaults)
        try expect(monitor.history == saved, "Invalid foreground samples should not corrupt the other app totals")
        try expect(monitor.recent == minuteHistory, "Restart lost the last five hours")
        try expect(monitor.history == saved && !monitor.observing, "Loading daily totals must not start observation")
        let sample: ForegroundCounter.History = [
            .chatGPT: [20261206: AppActivityDay(seconds: 300, switches: 7),
                       20261207: AppActivityDay(seconds: 5, switches: 0),
                       20261208: AppActivityDay(),
                       20261212: AppActivityDay(seconds: 8, switches: 2),
                       20261213: AppActivityDay(seconds: 0, switches: 1)],
            .antigravity: [20261213: AppActivityDay(seconds: 7, switches: 1)],
            .gemini: [20261213: AppActivityDay(seconds: 900, switches: 10)]
        ]
        let week = AppActivityPeriod(sample, enabled: [.chatGPT, .antigravity], range: .week, now: midnight, calendar: calendar)
        let month = AppActivityPeriod(sample, enabled: [.chatGPT, .antigravity], range: .month, now: midnight, calendar: calendar)
        try expect(month.dates.count == 30 && month.total() == .init(seconds: 320, switches: 11) &&
                   month.activeDays(.chatGPT) == 4 && month.total(.gemini) == AppActivityDay(),
                   "30-day totals did not include the eighth day or leaked disabled time")
        var dst = Calendar(identifier: .gregorian)
        dst.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let march = dst.date(from: DateComponents(year: 2026, month: 3, day: 20, hour: 16))!
        let spring = AppActivityPeriod([:], enabled: [], range: .month, now: march, calendar: dst)
        try expect(Set(spring.dates).count == 30 && spring.dates.allSatisfy { dst.startOfDay(for: $0) == $0 } &&
                   spring.end.timeIntervalSince(spring.dates[0]) == (29 * 24 - 1) * 3600,
                   "A DST change shifted a local time bar")
        try expect(PersonalApp(rawValue: "com.openai.codex") == .chatGPT && week.apps == [.chatGPT, .antigravity] &&
                   week.dates.count == 7 && week.dates.last == midnight && week.activeDays(.chatGPT) == 3 &&
                   week.total(.chatGPT) == AppActivityDay(seconds: 13, switches: 3) &&
                   week.total() == AppActivityDay(seconds: 20, switches: 4) &&
                   week.total(on: midnight) == AppActivityDay(seconds: 7, switches: 2) &&
                   week.total(.gemini) == AppActivityDay(),
                   "Time must count the shared ChatGPT host once and exclude disabled apps and expired days")
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: monitor.today)!
        monitor.checkpoint(at: tomorrow)
        try expect(monitor.today == tomorrow && monitor.history == saved && !monitor.observing,
                   "An idle midnight left yesterday's counters under Today")
        // Midnight can fall inside the rolling five hours when this test runs late in the day.
        let inRange = ForegroundCounter.minute(tomorrow) - lastMinute <= AppTimeRange.recentMinutes
        try expect(monitor.recent == (inRange ? minuteHistory : [:]), "Midnight changed the rolling window")
        monitor.checkpoint(at: tomorrow.addingTimeInterval(5 * 3600))
        try expect(monitor.recent.isEmpty, "Expired minutes survived an idle morning")
        monitor.checkpoint(at: Calendar.current.date(byAdding: .day, value: 30, to: recordedAt)!)
        try expect(AppActivityMonitor(defaults: defaults).history.isEmpty && defaults.data(forKey: "personalAppMinutes.v1") == nil,
                   "An expired app total survived relaunch")
    }

    private static func foregroundRetention() throws {
        let suite = "io.github.idealstarry.concertino.retention." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let calendar = Calendar.current, now = Date()
        func day(_ offset: Int) -> Int {
            AppActivityDay.key(calendar.date(byAdding: .day, value: offset, to: now)!, calendar: calendar)
        }
        let daily = "personalAppActivity.v1", minutes = "personalAppMinutes.v1"
        let extra = PersonalApp.mac("org.example.Synthetic")
        let value = AppActivityDay(seconds: 24, switches: 2)
        let invalid = AppActivityDay(seconds: -1, switches: 1)
        let saved: ForegroundCounter.History = [.muse: [day(-30): value, day(-29): value, day(0): value]]
        let damaged: ForegroundCounter.History = [extra: [day(-30): invalid, day(-29): invalid, day(0): value]]
        let staleMinute: ForegroundCounter.History = [extra: [ForegroundCounter.minute(now) - 301: invalid]]
        let unknown = Data("unknown storage format".utf8)
        defaults.set(try JSONEncoder().encode(saved), forKey: daily)
        defaults.set(try JSONEncoder().encode(damaged), forKey: daily + ".mac")
        defaults.set(try JSONEncoder().encode(staleMinute), forKey: minutes + ".mac")
        defaults.set(unknown, forKey: minutes)
        let monitor = AppActivityMonitor(defaults: defaults, frontmost: { fatalError("Recording is off") })
        func stored(_ key: String) throws -> ForegroundCounter.History {
            try JSONDecoder().decode(ForegroundCounter.History.self, from: defaults.data(forKey: key) ?? Data())
        }
        try expect(try stored(daily) == [.muse: [day(-29): value, day(0): value]] &&
                   stored(daily + ".mac") == [extra: [day(-29): invalid, day(0): value]] &&
                   defaults.data(forKey: minutes + ".mac") == nil && defaults.data(forKey: minutes) == unknown,
                   "Launch must age both app stores without erasing unrecognized formats or in-range records")
        try expect(!monitor.observing && monitor.history[extra] == [day(0): value] &&
                   monitor.summary(for: .month, enabled: [.muse, extra]).period.total() == .init(seconds: 72, switches: 6),
                   "Only valid samples in the last 30 local dates contribute to time and switches")
        monitor.checkpoint(at: calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!)
        try expect(try stored(daily) == [.muse: [day(0): value]] &&
                   stored(daily + ".mac") == [extra: [day(0): value]] && defaults.data(forKey: minutes) == unknown,
                   "A disabled monitor must expire damaged rows even if its validated totals did not change")
    }

    private static func allAppTime(_ home: URL) throws {
        let suite = "io.github.idealstarry.concertino.apps." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = "org.example.Reader"
        let reader = PersonalApp.mac(id)
        let all = ForegroundSelection(allApps: true)
        let selected = ForegroundSelection(selected: [reader])
        try expect(!WorkspacePreferences().recordAllApps && !ForegroundSelection().active &&
                   selected.app(id, regular: true) == reader && selected.app("org.example.Other", regular: true) == nil &&
                   all.app(id, regular: true) == reader && all.app(id, regular: false) == nil &&
                   all.app("com.openai.chat", regular: true) == .chatGPT &&
                   all.app("com.openai.codex", regular: true) == .chatGPT,
                   "App selection must respect opt-in, activation policy and the shared ChatGPT host")
        for invalid in [nil, "", "../window", "com.App\nTitle", String(repeating: "a", count: 256)] as [String?] {
            try expect(all.app(invalid, regular: true) == nil, "Invalid app identity reached local history")
        }
        let legacy = try JSONDecoder().decode(WorkspacePreferences.self, from:
            Data(#"{"recordedApps":["com.meta.endo","org.example.Reader"],"recordAllApps":"yes"}"#.utf8))
        try expect(legacy.recordedApps == [.muse] && !legacy.recordAllApps,
                   "Unknown legacy sources or invalid switches must not broaden consent")
        var prefs = WorkspacePreferences()
        prefs.recordAllApps = true
        prefs.disabledAgents = Set(Agent.allCases)
        let layout = WorkspaceLayout(preferences: prefs, agents: [], hasProjects: false, hasServers: false)
        try expect(layout.hasEntry(for: .insights) && layout.shows(.insights, on: .sidebar),
                   "All-app time must not depend on an installed assistant")
        prefs.recordedApps = [reader, .muse]
        prefs.save(in: defaults)
        let restored = WorkspacePreferences.load(from: defaults)
        try expect(restored.recordAllApps && restored.recordedApps == prefs.recordedApps,
                   "Changing scope lost the user's individual app choices")

        // Replay foreground changes without reading the tester's real foreground application.
        let now = Date(), start = now.addingTimeInterval(-30)
        let day = AppActivityDay.key(start, calendar: .current)
        let old = "[\"com.meta.endo\",{\"\(day)\":{\"seconds\":9,\"switches\":1}}]"
        defaults.set(Data(old.utf8), forKey: "personalAppActivity.v1")
        var foreground: (String?, Bool) = (nil, false)
        let monitor = AppActivityMonitor(defaults: defaults, frontmost: { foreground })
        monitor.configure([], allApps: true)
        foreground = (id, true)
        monitor.checkpoint(at: start)
        let before = monitor.summary(for: .month, enabled: [reader])
        foreground = ("org.example.Helper", false)
        monitor.checkpoint(at: start.addingTimeInterval(12))
        let recorded = monitor.summary(for: .month, enabled: [reader])
        try expect(before.period.total().seconds == 0 && recorded.period.total().seconds == 12 &&
                   recorded === monitor.summary(for: .month, enabled: [reader]),
                   "A new foreground interval must replace the snapshot, and redraws must reuse it")
        foreground = ("com.openai.chat", true)
        monitor.checkpoint(at: start.addingTimeInterval(18))
        foreground = ("com.openai.codex", true)
        monitor.checkpoint(at: start.addingTimeInterval(22))
        foreground = (nil, false)
        monitor.checkpoint(at: start.addingTimeInterval(26))
        monitor.configure([.muse])
        foreground = (id, true)
        monitor.checkpoint()
        monitor.configure([])
        let reloaded = AppActivityMonitor(defaults: defaults)
        let period = AppActivityPeriod(reloaded.history, enabled: Set(reloaded.history.keys), range: .month, now: now)
        try expect(!monitor.observing && !reloaded.observing && reloaded.recent == monitor.recent &&
                   period.total() == .init(seconds: 29, switches: 1) && period.total(reader).seconds == 12 &&
                   period.rankedApps == [reader, .muse, .chatGPT],
                   "Switching tracking scope, a non-regular window or a restart changed recorded durations")
        let enabled = Set(reloaded.history.keys)
        let month = reloaded.summary(for: .month, enabled: enabled)
        let hours = reloaded.summary(for: .hours, enabled: enabled)
        let week = reloaded.summary(for: .week, enabled: enabled)
        try expect(month === reloaded.summary(for: .month, enabled: enabled) &&
                   hours.today == period.total(on: reloaded.today) && week.today == hours.today &&
                   month.period.total() == period.total() && hours.period.dates.count == 30 &&
                   week.period.dates.count == 7 && month.period.dates.count == 30,
                   "Switching time ranges must reuse the correct chart and retain the full local day")
        let restricted = reloaded.summary(for: .month, enabled: [.muse])
        try expect(restricted.period.total().seconds == 9 && restricted.period.rankedApps == [.muse],
                   "Hidden apps must leave the chart immediately when the tracking scope changes")
        var otherZone = Calendar.current
        otherZone.timeZone = TimeZone(secondsFromGMT: otherZone.timeZone.secondsFromGMT() > 0 ? -36000 : 36000)!
        let shifted = reloaded.summary(for: .week, enabled: enabled, calendar: otherZone)
        try expect(shifted !== week && shifted.period.end == otherZone.startOfDay(for: reloaded.now),
                   "The same clock minute in another time zone needs new day boundaries")
        reloaded.checkpoint(at: reloaded.now.addingTimeInterval(60))
        let next = reloaded.summary(for: .hours, enabled: enabled)
        try expect(next.period.end == hours.period.end.addingTimeInterval(60),
                   "Advance rolling bars even if no new foreground app was recorded")
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: reloaded.today)!
        reloaded.checkpoint(at: tomorrow)
        try expect(reloaded.summary(for: .month, enabled: enabled).today == AppActivityDay(),
                   "Yesterday's total must not survive midnight")
        var many = reloaded.history
        for index in 1...100 { many[.mac("org.example.App\(index)")] = [day: .init(seconds: Double(index))] }
        let crowded = AppActivityPeriod(many, enabled: Set(many.keys), range: .month, now: now)
        let segments = crowded.segments(on: Calendar.current.startOfDay(for: start))
        let slots = Set(segments.compactMap { $0.id.flatMap(crowded.slot) })
        try expect(segments.count == 7 && slots.count == 6 && segments.first?.id == nil &&
                   crowded.rankedApps.count == many.count &&
                   segments.reduce(0) { $0 + $1.seconds } == crowded.total(on: Calendar.current.startOfDay(for: start)).seconds,
                   "A busy day must keep distinct leaders, every app in the list and every second in the chart")
        let data = defaults.data(forKey: "personalAppActivity.v1")!
        try expect(!String(decoding: data, as: UTF8.self).contains(id), "An extra app broke legacy history")
        reloaded.checkpoint(at: Calendar.current.date(byAdding: .day, value: 30, to: now)!)
        try expect(AppTimeRange.allCases.allSatisfy {
            reloaded.summary(for: $0, enabled: enabled).period.rankedApps.isEmpty
        }, "Expired times must leave every cached range")
        for key in ["personalAppActivity.v1", "personalAppMinutes.v1"] {
            try expect(defaults.data(forKey: key) == nil && defaults.data(forKey: key + ".mac") == nil,
                       "The 30-day limit left expired app data")
        }

        let url = home.appendingPathComponent("Example Reader.app")
        let info = url.appendingPathComponent("Contents/Info.plist")
        try FileManager.default.createDirectory(at: info.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListEncoder().encode(["CFBundleIdentifier": id, "CFBundlePackageType": "APPL"]).write(to: info)
        prefs.recordAllApps = false
        prefs.recordedApps = []
        prefs.save(in: defaults)
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home))
        try expect(!store.addTimeSources([home]) && !store.recordsAppTime, "A folder enabled app tracking")
        try expect(store.addTimeSources([url]) && store.recordingApps == [reader] && !store.workspace.recordAllApps,
                   "Selecting a single local app did not scope recording to that app")
        store.route = .insights
        store.insightTab = .statistics
        store.workspace.recordedApps = []
        try expect(!store.appActivity.observing && store.route == .insights && store.insightTab == .timeline &&
                   !store.insightTabs.contains(.statistics),
                   "Disabling the last time source stops recording and returns Insights to the timeline")
    }

    private static func installedSources(_ home: URL, _ defaults: UserDefaults) throws {
        let missing = home.appendingPathComponent("Missing.app")
        let trashed = home.appendingPathComponent(".Trash/Muse.app")
        let externalTrash = home.appendingPathComponent(".Trashes/501/Muse.app")
        let muse = home.appendingPathComponent("Muse.app")
        let chat = home.appendingPathComponent("ChatGPT.app")
        for url in [trashed, externalTrash, muse, chat] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        func installed() -> [PersonalApp: URL] {
            PersonalApp.installations { id in
                switch id {
                case PersonalApp.muse.rawValue: [missing, trashed, externalTrash, muse]
                case PersonalApp.chatGPT.rawValue: [missing]
                case "com.openai.chat": [chat]
                default: []
                }
            }
        }
        var preferences = WorkspacePreferences()
        preferences.recordedApps = [.muse]
        preferences.save(in: defaults)
        let today = AppActivityDay.key(Date(), calendar: .current)
        let history: ForegroundCounter.History = [.muse: [today: AppActivityDay(seconds: 90, switches: 1)]]
        defaults.set(try JSONEncoder().encode(history), forKey: "personalAppActivity.v1")
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home), appInstallations: installed())
        try expect(store.appInstallations == [.chatGPT: chat, .muse: muse] && store.recordingApps == [.muse] &&
                   store.layout(hasServers: false).shows(.insights, on: .sidebar) && store.insightTabs.contains(.statistics),
                   "Stale application URLs must not hide a second valid copy or opt in another app")
        store.route = .insights
        store.insightTab = .statistics
        try FileManager.default.removeItem(at: muse)
        store.updateAppInstallations(installed())
        try expect(store.appInstallations == [.chatGPT: chat] && store.recordingApps.isEmpty &&
                   !store.appActivity.observing && !store.insightTabs.contains(.statistics) &&
                   store.route == .insights && store.insightTab == .timeline &&
                   store.layout(hasServers: false).shows(.insights, on: .sidebar),
                   "After the last tracked app is removed, keep Insights available without its statistics tab")
        try expect(store.appActivity.history == history && store.workspace.recordedApps == [.muse] &&
                   WorkspacePreferences.load(from: defaults).recordedApps == [.muse],
                   "Removing an app must preserve its history and recording preference")
        try FileManager.default.createDirectory(at: muse, withIntermediateDirectories: true)
        let restored = AppStore(defaults: defaults, localIndex: LocalIndex(home: home), appInstallations: installed())
        try expect(restored.recordingApps == [.muse] && restored.insightTab == .statistics &&
                   restored.appActivity.history == history, "Reinstalling restores only the opted-in app")
    }

    private static func liveRules() throws {
        let rules: [MihomoRule] = [
            .init(index: 0, type: "RuleSet", payload: "Work", proxy: "Relay"),
            .init(index: 1, type: "RuleSet", payload: "Work", proxy: "DIRECT"),
            .init(index: 2, type: "Domain", payload: "example.net", proxy: "Relay"),
            .init(index: 3, type: "Match", payload: "", proxy: "DIRECT"),
            .init(index: 4, type: "Domain", payload: "paused.example", proxy: "Relay", disabled: true),
            .init(index: 5, type: "ProcessPath", payload: "", proxy: "Relay")
        ]
        let index = RuleConnectionCatalog(rules)
        let sample: [MihomoRuleMatch: Int] = [
            .init(type: "RuleSet", payload: "Work", chains: ["One", "Relay"]): 2,
            .init(type: "RuleSet", payload: "Work", chains: ["Two", "Relay"]): 1,
            .init(type: "Match", payload: "", chains: ["DIRECT"]): 4,
            .init(type: "Domain", payload: "paused.example", chains: ["Relay"]): 1
        ]
        let live = index.snapshot(sample)
        try expect(live.active.map(\.count) == [3, 4] && live.active.first?.policy == "Relay" &&
                   live.idle.count == 2 && live.disabled.count == 1 && live.count == 5,
                   "Count each live connection once across chains and duplicate conditions, including Match")
        try expect(live.row(live.disabled[0]).count == 1 && live.row(live.idle[0]).policy == "DIRECT" &&
                   live.row(live.idle[1]).payload == "example.net",
                   "A surviving connection must not re-enable an explicitly disabled rule")
        let later = index.snapshot([:])
        try expect(later.active.isEmpty && later.idle.count == 4 && later.disabled.count == 1,
                   "Releasing connections clears matches without disabling any rule")
        try expect(RuleConnectionCatalog([]).snapshot(sample).count == 0,
                   "Missing rule data cannot turn disabled rules into live rules")
        let old = MihomoRule(index: 0, type: "RuleSet", payload: "Work", proxy: "Relay", disabled: true)
        let mixed = RuleConnectionCatalog([old, rules[1]]).snapshot(sample)
        try expect(mixed.active.isEmpty && mixed.idle.count == 1 && mixed.disabled.count == 1 &&
                   mixed.row(mixed.disabled[0]).count == 3 && mixed.row(mixed.idle[0]).count == 0,
                   "A disabled policy and a live policy with the same condition stay separate")
        let duplicates = RuleConnectionCatalog([old, rules[0], rules[0]]).snapshot(sample)
        try expect(duplicates.active.map(\.count) == [3] && duplicates.idle == [2] &&
                   duplicates.row(0).count == 0 && duplicates.row(1).count == 3,
                   "Credit the first enabled copy of the policy exactly once")
        let unknown = index.snapshot([
            .init(type: "RuleSet", payload: "Work", chains: ["Relay", "Former"]): 2,
            .init(type: "RuleSet", payload: "Work", chains: ["DIRECT", ""]): 4,
            .init(type: "RuleSet", payload: "Work", chains: []): 1
        ])
        try expect(unknown.active.isEmpty && unknown.remaining.isEmpty,
                   "A missing, private or replaced outer policy does not credit an inner hop")
        let managed = VPNPreferences(source: .automatic)
        let manual = VPNPreferences(source: .mihomo, socket: "/tmp/fixture.sock")
        try expect(managed.trafficSocket(controller: "/tmp/core.sock", managed: false) == nil &&
                   managed.trafficSocket(controller: "/tmp/core.sock", managed: true) == "/tmp/core.sock" &&
                   manual.trafficSocket(controller: "/tmp/core.sock", managed: true) == "/tmp/fixture.sock" &&
                   VPNPreferences(source: .system).trafficSocket(controller: "/tmp/core.sock", managed: true) == nil,
                   "The rule catalog and connection sample must come from the same selected controller")
    }

    private static func vpn(_ home: URL) async throws {
        try liveRules()
        let types = VPNStatus.proxyTypes([kSCPropNetProxiesHTTPEnable as String: 1,
                                          kSCPropNetProxiesSOCKSEnable as String: true,
                                          kSCPropNetProxiesHTTPSEnable as String: 0])
        let system = VPNStatus(connected: [], proxies: types)
        try expect(types == ["HTTP", "SOCKS"] && system.vpnLabel(in: .english) == "None reported",
                   "A system proxy was mislabeled as an active VPN")
        let concurrent = VPNStatus(connected: ["Campus VPN", "Office VPN"], proxies: types)
        try expect(concurrent.proxyLabel(in: .english) == "HTTP · SOCKS" &&
                   concurrent.vpnLabel(in: .english) == "Campus VPN, Office VPN",
                   "System VPN names must stay separate from system proxy protocols")
        let systemOnly = VPNPreferences(source: .system)
        try expect(!VPNPreferences().showsAppTraffic(hasProfile: false, managed: false) &&
                   VPNPreferences().showsAppTraffic(hasProfile: true, managed: false) &&
                   VPNPreferences().showsAppTraffic(hasProfile: false, managed: true) &&
                   VPNPreferences(source: .mihomo, socket: "/tmp/example.sock").showsAppTraffic(hasProfile: false, managed: false) &&
                   !systemOnly.showsAppTraffic(hasProfile: true, managed: true),
                   "Skip empty diagnostics on first use while preserving explicit traffic sources")
        let result = await systemOnly.applications(sockets: nil, controller: nil)
        try expect(result == nil, "System mode accessed a traffic controller")
        for invalid in ["", "relative.sock", "http://localhost:9090", "//host/controller", "/tmp/first\n/second", "/tmp/\0"] {
            try expect(VPNPreferences(source: .mihomo, socket: invalid).customPath == nil, "Invalid local socket accepted")
        }
        let unavailable = VPNPreferences(source: .mihomo, socket: home.appendingPathComponent("absent.sock").path)
        let routes = await unavailable.applications(sockets: nil, controller: nil)
        try expect(routes == nil, "Custom mode silently queried Clash Verge instead")
    }
}

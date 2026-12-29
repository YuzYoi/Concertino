#if !CONCERTINO_PORTABLE_TEST
import AppKit
import SwiftUI
import XCTest
@testable import Concertino
@testable import ConcertinoCore

final class MenuAppearanceTests: XCTestCase {
    @MainActor func testOpenPanelRepaintsInPlace() throws {
        _ = NSApplication.shared
        let suite = "io.github.idealstarry.concertino.menu-palette." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home))
        var profile = Profile()
        profile.sessions = 1
        store.library.profiles[.codex] = profile
        let menu = UsageMenu(store: store) {}
        let panel = try XCTUnwrap(menu.preparePanel(menu.makeMenu(),
            button: NSRect(x: 460, y: 800, width: 28, height: 28),
            screen: NSRect(x: 0, y: 0, width: 1280, height: 800)))
        defer { panel.close() }
        let content = try XCTUnwrap(panel.contentView as? UsageMenuContent)
        let rule = try XCTUnwrap(content.rows.compactMap { $0 as? NSBox }.first)
        let originalRows = content.rows
        let frames = originalRows.map(\.frame)
        let originalFrame = panel.frame
        let colored = store.colorAgentIcons
        XCTAssertFalse(store.pageIvory)
        for ivory in [false, true, false] {
            store.pageIvory = ivory
            for name: NSAppearance.Name in [.aqua, .darkAqua] {
                panel.appearance = NSAppearance(named: name)
                panel.displayIfNeeded()
                let fill = try XCTUnwrap(content.layer?.backgroundColor)
                let expected = ivory ? NSColor(PagePalette.color(.panel, dark: name == .darkAqua))
                    : Surface.cardColor(for: content.effectiveAppearance)
                XCTAssertEqual(fill, expected.cgColor)
                XCTAssertEqual(rule.boxType, ivory ? .custom : .separator)
                XCTAssertTrue(menu.panel === panel)
                XCTAssertEqual(content.rows, originalRows)
                XCTAssertEqual(content.rows.map(\.frame), frames)
                XCTAssertEqual(panel.frame, originalFrame)
                XCTAssertEqual(store.colorAgentIcons, colored)
            }
        }
    }
}
#endif

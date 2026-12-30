import AppKit
import SwiftUI
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum SessionNavigationChecks {
    static func checkDailyUpdates() async throws {
        let suite = "io.github.idealstarry.concertino.daily." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86_400
        var calls = 0
        var response = AppUpdate(status: .available, version: "0.1.0")
        func checker(_ build: Int = 76) -> DailyUpdateCheck {
            DailyUpdateCheck(defaults: defaults, build: build) {
                calls += 1
                return response
            }
        }
        let checks = checker()
        try expect(checks.enabled && !checks.available && !checks.showsBadge && calls == 0,
                   "Enabling daily checks alone should not put a button in the sidebar")
        let scheduled = checks.checkIfDue(now: start)
        try expect(scheduled != nil && checks.checkIfDue(now: start) == nil, "Coalesce launch and wake")
        let manual = await checks.check(now: start)
        let automatic = await scheduled?.value
        try expect(automatic == manual && manual == response && calls == 1 && checks.showsBadge,
                   "An overlapping manual check should share the scheduled request and badge")
        let relaunched = checker()
        try expect(relaunched.available && !checker(77).available &&
                   relaunched.checkIfDue(now: start.addingTimeInterval(day - 1)) == nil,
                   "Restore the badge for this build and respect the 24-hour limit across launches")
        response = AppUpdate(status: .failed)
        let failed = await relaunched.checkIfDue(now: start.addingTimeInterval(day))?.value
        try expect(failed?.status == .failed && calls == 2 && relaunched.available &&
                   relaunched.checkIfDue(now: start.addingTimeInterval(day + 60)) == nil,
                   "A failed daily check must neither clear a known update nor retry every minute")
        relaunched.enabled = false
        let disabled = checker()
        try expect(!relaunched.showsBadge && disabled.available && !disabled.showsBadge,
                   "Disabling daily checks hides an existing badge immediately and after relaunch")
        let later = start.addingTimeInterval(2 * day)
        try expect(!disabled.enabled && disabled.checkIfDue(now: later) == nil, "Remember the opt-out after relaunch")
        response = AppUpdate(status: .current)
        let current = await disabled.check(now: later)
        try expect(current == response && !checker().available && !disabled.showsBadge && calls == 3,
                   "Allow manual checks while disabled and clear an obsolete badge")
        disabled.enabled = true
        try expect(checker().enabled && !disabled.showsBadge && disabled.checkIfDue(now: later) == nil,
                   "Re-enabling should not repeat a recent manual check")
        response = AppUpdate(status: .available)
        disabled.enabled = false
        let upgrade = await disabled.check(now: later)
        try expect(upgrade == response && disabled.available && !disabled.showsBadge,
                   "A manual check cannot bring back the badge while daily checks are disabled")
        disabled.enabled = true
        try expect(disabled.showsBadge, "Restore the known update when daily checks are re-enabled")
        response = AppUpdate(status: .current)
        _ = await disabled.check(now: later)
        response = AppUpdate(status: .available)
        let cancelled = disabled.checkIfDue(now: later.addingTimeInterval(day))
        disabled.enabled = false
        _ = await cancelled?.value
        try expect(cancelled?.isCancelled == true && !disabled.available, "Opting out cancels an automatic request")
        disabled.enabled = true
        let quitting = disabled.checkIfDue(now: later.addingTimeInterval(2 * day))
        disabled.stop()
        _ = await quitting?.value
        try expect(quitting?.isCancelled == true && !disabled.available &&
                   disabled.checkIfDue(now: later.addingTimeInterval(3 * day)) == nil,
                   "A queued timer or late result must not revive the checker after shutdown")
        let resumed = checker()
        try expect(resumed.checkIfDue(now: start) == nil,
                   "A clock correction must not immediately start a second request")
        let afterClockChange = resumed.checkIfDue(now: start.addingTimeInterval(day))
        _ = await afterClockChange?.value
        try expect(afterClockChange != nil && resumed.available,
                   "After a clock correction the next check is still due within a day")

        let interrupted = checker()
        interrupted.enabled = true
        let lost = interrupted.checkIfDue(now: start.addingTimeInterval(30 * day))
        lost?.cancel()
        _ = await lost?.value
        let next = interrupted.checkIfDue(now: start.addingTimeInterval(31 * day))
        let recovered = await next?.value
        try expect(lost != nil && recovered == response, "A cancelled request must not block later checks")
    }

    private static func checkQuitConfirmation() throws {
        for language in AppLanguage.allCases {
            let alert = QuitConfirmation.alert(in: language)
            try expect(alert.messageText == language.text("Quit Concertino?") &&
                       alert.buttons.map(\.title) == [language.text("Quit"), language.text("Cancel")] &&
                       alert.buttons[0].keyEquivalent.isEmpty && alert.buttons[1].keyEquivalent == "\r" &&
                       alert.window.defaultButtonCell === alert.buttons[1].cell &&
                       alert.window.initialFirstResponder === alert.buttons[1],
                       "Return and initial focus should favor Cancel in \(language)")
            let editing = QuitConfirmation.alert(in: language, unsaved: true)
            try expect(editing.informativeText == language.text("Your unsaved writing edits will be lost.") &&
                       editing.buttons.first?.title == language.text("Discard and quit") &&
                       editing.window.defaultButtonCell === editing.buttons.last?.cell, "Protect unsaved writing")
            let badge = SidebarFooter.UpdateBadge(tint: AppPalette.iris) {}
            let expanded = NSHostingView(rootView: SidebarFooter(compact: false, update: badge,
                openSettings: {}).environment(\.appLanguage, language)).fittingSize
            let compact = NSHostingView(rootView: SidebarFooter(compact: true, update: badge,
                openSettings: {}).environment(\.appLanguage, language)).fittingSize
            let button = DesignTokens.iconButtonSize
            try expect(expanded.width <= DesignTokens.railExpandedWidth && expanded.height <= 50 &&
                       compact.width == button && compact.height == 3 * button + 2 * 8 + 11,
                       "The update button must fit beside Quit or stack above it in \(language)")
        }
    }

    private static func checkInitialWindowSize() throws {
        let minimum = NSSize(width: 970, height: 880)
        try expect(DesignTokens.minimumWindowSize == minimum &&
                   DesignTokens.initialWindowSize(in: nil) == minimum &&
                   DesignTokens.initialWindowSize(in: NSSize(width: 1512, height: 949)) == minimum,
                   "Start at the agreed main window size on the reference display")
        for screen in [NSSize(width: 1280, height: 700), NSSize(width: 1512, height: 949),
                       NSSize(width: 1920, height: 1060), NSSize(width: 1024, height: 1420),
                       NSSize(width: 704, height: 800), NSSize(width: 2560, height: 1440)] {
            let size = DesignTokens.initialWindowSize(in: screen)
            let floor = DesignTokens.windowMinimum(in: screen)
            try expect(floor.width == min(minimum.width, screen.width) && floor.height == min(minimum.height, screen.height)
                       && size.width >= floor.width && size.height >= floor.height &&
                       size.width <= screen.width && size.height <= screen.height,
                       "The minimum can only shrink to fit the visible screen")
            let visible = CGRect(origin: CGPoint(x: -screen.width, y: 42), size: screen)
            let old = CGRect(x: -350, y: 8, width: 640, height: 480)
            let restored = DesignTokens.restoredWindowFrame(old, in: visible)
            try expect(restored.size == floor && visible.contains(restored),
                       "Restore an old small frame on the same screen without clipping its bottom or right edge")
            if size.width > minimum.width {
                try expect(abs(size.width - size.height * minimum.width / minimum.height) <= 1,
                           "Larger first launches should retain their proportions")
            }
        }
        let larger = CGRect(x: 42, y: 50, width: 1234, height: 906)
        try expect(DesignTokens.restoredWindowFrame(larger, in: CGRect(x: 0, y: 0, width: 1512, height: 980)) == larger,
                   "A larger window should not return to its minimum on reopen")
        let large = DesignTokens.initialWindowSize(in: NSSize(width: 2560, height: 1440))
        try expect(large.width > minimum.width && large.height > minimum.height, "Scale up on larger displays")
        let window = NSWindow(contentRect: larger, styleMask: [.titled, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        let host = NSHostingController(rootView: Color.clear)
        window.installLibraryContent(host)
        let area = CGRect(x: 0, y: 0, width: 1512, height: 949)
        let smallest = CGRect(origin: CGPoint(x: 24, y: 30), size: minimum)
        window.setFrame(smallest, display: false)
        for hasToolbar in [true, false, true] {
            if !hasToolbar { window.toolbar = nil }
            window.applyLibraryMinimum(in: area, restoringToolbar: hasToolbar)
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            try expect(window.minSize == minimum && window.contentMinSize == minimum && window.frame == smallest
                       && (window.toolbar != nil) == hasToolbar,
                       "Restoring the title bar after full screen must not add extra height")
        }
        let short = CGRect(x: -1024, y: 25, width: 1024, height: 600)
        window.applyLibraryMinimum(in: short)
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        try expect(window.minSize == NSSize(width: 970, height: 600) && short.contains(window.frame)
                   && host.view.frame == window.contentView?.bounds,
                   "Small displays must keep the bottom edge accessible")
        window.applyLibraryMinimum(in: area)
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        try expect(window.minSize == minimum && window.frame.height >= minimum.height
                   && host.view.frame == window.contentView?.bounds,
                   "Hosted content must restore the regular minimum after leaving a short screen")
        try checkPageHeader()
    }

    private static func checkPageHeader() throws {
        let inset = DetailLayout.pageInset * 2
        let compactWidth = 640 - DesignTokens.railExpandedWidth - 1 - inset
        for language in AppLanguage.allCases {
            for loading in [false, true] {
                func header(_ width: CGFloat) -> CGFloat {
                    let tabs: [InsightTab] = [.statistics, .timeline, .weekly]
                    let sample = DetailPageTabs(selection: .constant(.statistics), modes: tabs,
                                                label: language.text("Insights"), loading: loading) {
                        language.text($0.rawValue)
                    }.frame(width: width).environment(\.appLanguage, language)
                    return NSHostingView(rootView: sample).fittingSize.height
                }
                let compact = header(compactWidth)
                try expect(header(700) == compact && compact == 26,
                           "Only one stable tab row should be present, even on compact or loading pages")
                let project = "Example"
                try expect(LibraryView.Page.root(.ensemble("/sample")).projectTitle(project, in: language)
                           == language.text("Ensemble") + " · " + project &&
                           LibraryView.Page.session("sample", depth: 1).projectTitle(project, in: language) == project &&
                           LibraryView.Page.root(.project("/sample")).projectTitle(project, in: language) == project,
                           "Only Ensemble prefixes the project name. Sessions keep their project breadcrumb.")
            }
        }
    }

    private static func checkWideLayout() throws {
        let reader = LibraryView.Page.session("s", depth: 1)
        let dashboard = LibraryView.Page.root(.profile(.codex))
        let collaboration = LibraryView.Page.root(.ensemble("/A"))
        try expect(!collaboration.isReader && !dashboard.isReader && !LibraryView.Page.root(.insights).isReader &&
                   LibraryView.Page.root(.project("/A")).isReader &&
                   LibraryView.Page.root(.chats).isReader && reader.isReader,
                   "The top bar must use the width of its current page")
        for pixel: CGFloat in [0.5, 1] {
            for width: CGFloat in [970, 1028, 1029, 1244, 1245, 1300, 1301, 1512, 1728, 1754, 1920, 2560, 3440] {
                for rail in [DesignTokens.railCompactWidth, DesignTokens.railExpandedWidth, 340] {
                    let pane = LibraryColumns(windowWidth: width, rail: rail, pixel: pixel, expanded: 340)
                    let inset = DetailLayout.readerInset(in: pane.detailWidth)
                    let transcript = pane.detailWidth - 2 * inset
                    let room = DetailLayout(viewport: CGSize(width: pane.detailWidth, height: 1080))
                    let ensemble = EnsembleLayout(width: pane.dashboardPageWidth, gap: room.gap)
                    try expect(ensemble.pairedPreferences && !ensemble.stackedControls &&
                               pane.gutter(for: collaboration) == pane.gutter(for: dashboard) &&
                               ensemble.contentWidth == pane.dashboardPageWidth - 2 * DetailLayout.pageInset,
                               "Ensemble should extend as far as the other dashboards, including its toolbar")
                    try expect(inset >= DetailLayout.pageInset && transcript >= pane.detailWidth * 0.8 &&
                               (pane.detailWidth > 900 || inset == DetailLayout.pageInset),
                               "Wide sessions should use the pane while compact sessions keep normal page margins")
                    for page in [reader, dashboard, collaboration] {
                        let used = page.isReader ? transcript + 2 * DetailLayout.pageInset
                            : pane.dashboardPageWidth
                        let margin = pane.gutter(for: page)
                        try expect(margin.truncatingRemainder(dividingBy: pixel) == 0 &&
                                   abs(used + 2 * margin - pane.detailWidth) <= pixel,
                                   "Center the page within the space remaining beside the sidebar")
                        let toggle = pane.toggleLeading
                        let origin = pane.titleLeading(back: false, toggleLeading: toggle, gutter: margin)
                        let afterToggle = toggle + DesignTokens.iconButtonSize + 12 - pane.railWidth - pixel
                        try expect(origin == max(afterToggle, margin + DetailLayout.pageInset),
                                   "The toolbar title must line up with the card edge and clear the sidebar control")
                    }
                }
            }
        }
        let short = DetailLayout(viewport: CGSize(width: 2560, height: 880))
        let tall = DetailLayout(viewport: CGSize(width: 1920, height: 1080))
        try expect(short.gap == DetailLayout.defaultValue.gap && tall.gap > short.gap &&
                   short.topInset == 18 && tall.topInset == short.topInset &&
                   tall == DetailLayout(viewport: CGSize(width: 3440, height: 1440)),
                   "Keep the top edge fixed and expand card gaps only when both dimensions allow")
        for (window, cap) in [(1512, 1080), (1920, 1200), (2560, 1240)] {
            let open = LibraryColumns(windowWidth: CGFloat(window), rail: 220, pixel: 0.5)
            let closed = LibraryColumns(windowWidth: CGFloat(window), rail: 54, pixel: 0.5)
            try expect(open.dashboardPageWidth == CGFloat(cap) + 2 * DetailLayout.pageInset &&
                       open.dashboardPageWidth == closed.dashboardPageWidth,
                       "Keep a wide dashboard stable when toggling the sidebar")
            let openReader = open.detailWidth - 2 * DetailLayout.readerInset(in: open.detailWidth)
            let closedReader = closed.detailWidth - 2 * DetailLayout.readerInset(in: closed.detailWidth)
            try expect(openReader > CGFloat(cap) && closedReader > openReader,
                       "The session toolbar and reply editor must gain space when the sidebar closes")
        }
        var previousMeasure: CGFloat = 0
        var previousIncrease: CGFloat = 0
        for window in stride(from: CGFloat(970), through: 3440, by: 1) {
            let pane = window - DesignTokens.railExpandedWidth - 0.5
            let measure = pane - 2 * DetailLayout.readerInset(in: pane)
            let increase = TranscriptTypography(windowWidth: window).increase
            try expect(measure > previousMeasure && (0...0.25).contains(increase - previousIncrease),
                       "A one-point resize must not narrow the reader or make its text jump by a full point")
            previousMeasure = measure
            previousIncrease = increase
        }
        for (gap, split): (CGFloat, CGFloat) in [(14, 596), (18, 604)] {
            for width: CGFloat in [420, 594.5, 595, 686, 694, split - 0.5, split, 749.5, 970, 1024, 1288] {
                let layout = EnsembleLayout(width: width, gap: gap)
                let expectedPair = width >= split
                let used = expectedPair ? 2 * (layout.columnWidth + gap) : layout.contentWidth
                try expect(used == width - 2 * DetailLayout.pageInset &&
                           layout.pairedPreferences == expectedPair && (expectedPair ? layout.columnWidth : used) >= 260 &&
                           layout.stackedControls == (width < 595),
                           "Roles and models must align with the editor below")
            }
        }
    }

    private static func checkColumns() throws {
        let iconBox = CGRect(x: 0, y: 0, width: 18, height: 18)
        for step in 0...10 {
            let fraction = CGFloat(step) / 10
            let folder = ProjectFolderOutline(opening: fraction)
            let outline = folder.path(in: iconBox).strokedPath(ProjectFolderOutline.stroke)
            let bounds = outline.cgPath.boundingBoxOfPath
            try expect(abs(bounds.midX - iconBox.midX) < 0.01 && abs(bounds.midY - iconBox.midY) < 0.01 &&
                       iconBox.contains(bounds),
                       "Opening the folder shifted its optical center or clipped its stroke")
            let gap = stride(from: CGFloat(5.5), through: 8 - 1.25 * fraction, by: 0.25)
            try expect(gap.allSatisfy { !outline.contains(CGPoint(x: 11, y: $0)) },
                       "The project folder shoulder and front edge are too close at sidebar size")
        }
        for selected in [false, true] {
            for presented in [false, true] {
                let project = NSHostingView(rootView: RailIconButton(icon: .symbol("folder"), label: "Projects",
                                                                    selected: selected, presented: presented) {})
                try expect(project.fittingSize == CGSize(width: 36, height: 32),
                           "Showing a project menu must preserve the full rail hit target")
            }
        }
        let paths = ["A", "B", "C", "D"]
        try expect(ProjectTreeLayout.sessionHeight(count: 0) == ProjectTreeLayout.empty &&
                   ProjectTreeLayout.sessionHeight(count: 1) == ProjectTreeLayout.session &&
                   ProjectTreeLayout.sessionHeight(count: 7) == 215 &&
                   ProjectTreeLayout.sessionHeight(count: 11) == 339 &&
                   ProjectTreeLayout.sessionHeight(count: 5_000) == ProjectTreeLayout.sessionHeight(count: 11),
                   "Standalone fits only its rows and the gaps between them, with no disclosure or trailing gap")
        var measured: [String] = []
        func popover(_ expanded: Set<String>, count: Int) -> CGFloat {
            ProjectTreeLayout.popoverHeight(paths: paths, expanded: expanded) { measured.append($0); return count }
        }
        try expect(popover([], count: 0) == 134 && measured.isEmpty,
                   "Closed folders should fit exactly without reading any conversations")
        try expect(popover(["B"], count: 4) == 258 && measured == ["B"],
                   "The popover should grow by one row and gap per visible conversation")
        try expect(popover(["C"], count: 0) == 162, "An empty filtered folder needs one empty-state row")
        measured.removeAll()
        try expect(popover(Set(paths), count: 5_000) == ProjectTreeLayout.popoverLimit && measured == ["A"],
                   "Long trees should scroll and stop measuring once the popover is full")
        let wide = DesignTokens.railExpandedWidth, narrow = DesignTokens.railCompactWidth
        for pixel: CGFloat in [0.5, 1] {
            let threshold = 340 + pixel + DesignTokens.minimumConversationWidth
            for width in [DesignTokens.minimumWindowSize.width, threshold - pixel, threshold, 963, 1080, 1377, 1920] {
                let open = LibraryColumns(windowWidth: width, rail: wide, pixel: pixel)
                let closed = LibraryColumns(windowWidth: width, rail: narrow, pixel: pixel)
                try expect(open.showsLabels && !closed.showsLabels &&
                           open.navigationOpacity == 1 && closed.navigationOpacity == 1,
                           "Both navigation layouts should finish fully visible")
                try expect(closed.detailWidth == open.detailWidth + wide - narrow,
                           "All available width should go to the reader")
                let sizing = SidebarSizing(window: width, pixel: pixel)
                try expect(sizing.width(.nan) == wide && sizing.width(-500) == wide &&
                           sizing.width(5000) == min(340, width - pixel - DesignTokens.minimumConversationWidth),
                           "The tree divider must stop at both limits")
                for desired: CGFloat in [0, 253.83, 291.12, 750, 3000] {
                    let result = sizing.width(desired)
                    let columns = LibraryColumns(windowWidth: width, rail: result, pixel: pixel, expanded: result)
                    try expect(result >= wide && result <= 340 && result.truncatingRemainder(dividingBy: pixel) == 0 &&
                               columns.detailWidth >= DesignTokens.minimumConversationWidth && columns.navigationOpacity == 1,
                               "Dragging must stay pixel aligned across screen scales")
                }
                // Include fractional widths, reversals and out-of-bounds inputs.
                for rail in [wide + 1, wide - 0.2, 184.91, 166.23, 81.19, narrow - 0.3, 96.8, 208.12, wide] {
                    let frame = LibraryColumns(windowWidth: width, rail: rail, pixel: pixel)
                    try expect((narrow...wide).contains(frame.railWidth) &&
                               frame.railWidth.truncatingRemainder(dividingBy: pixel) == 0 &&
                               frame.railWidth + pixel + frame.detailWidth == width,
                               "The session list must meet the divider at a physical pixel on every frame")
                    try expect(frame.detailWidth == open.detailWidth + (wide - frame.railWidth),
                               "A sidebar animation must use the entire reader width")
                    try expect((0...1).contains(frame.navigationOpacity), "Invalid sidebar fade during a reversal")
                }
            }
        }
    }

    private static func checkMetadata() throws {
        let width = DesignTokens.minimumConversationWidth - 2 * DetailLayout.pageInset
        let session = Session(agent: .antigravity, uuid: UUID().uuidString,
                              title: String(repeating: "Archived child • 子会话 ", count: 10), roots: [],
                              updated: Date(timeIntervalSince1970: 1_798_000_000), archived: true,
                              isChild: true, isSideChat: false, projectID: nil,
                              sourceFile: URL(fileURLWithPath: "/dev/null"), antigravityOrigin: .desktop)
        for language in AppLanguage.allCases {
            for compact in [false, true] {
                let row = SessionRow(session: session, compact: compact).environment(\.appLanguage, language)
                let base = compact ? DesignTokens.railExpandedWidth - 32 : 510
                let closed = base + DesignTokens.railExpandedWidth - DesignTokens.railCompactWidth
                let before = NSHostingView(rootView: row.frame(width: base)).fittingSize
                let after = NSHostingView(rootView: row.frame(width: closed)).fittingSize
                try expect(before.height == after.height && before.height > 0,
                           "Long session titles must keep a stable row height in \(language)")
            }
            let header = SessionMetadata(session: session).environment(\.appLanguage, language)
            let narrow = NSHostingView(rootView: header.frame(width: width)).fittingSize
            let wide = NSHostingView(rootView: header.frame(width: 640)).fittingSize
            let title = Text(verbatim: session.displayTitle(in: language)).font(.system(size: 21)).lineLimit(1)
            let line = NSHostingView(rootView: title).fittingSize.height
            try expect(wide.height == line && narrow.height >= wide.height && narrow.height <= 44,
                       "Session metadata fits one or two lines in \(language)")
            if language == .japanese {
                try expect(narrow.height > wide.height, "Keep the client and timestamp intact above long status labels")
            }
        }
    }

    private static func checkLocalizedSearch(_ store: AppStore, source: Session) throws {
        let library = store.library, original = store.language
        let path = source.roots[0], route = Route.project(path)
        let target = Session(agent: .antigravity, uuid: UUID().uuidString, title: Session.untitledTitle,
                             roots: [path], updated: source.updated, archived: false, isChild: false,
                             isSideChat: false, projectID: nil, sourceFile: source.sourceFile)
        let chat = Session(agent: .codex, uuid: UUID().uuidString, title: Session.untitledTitle,
                           roots: [], updated: source.updated, archived: false, isChild: false,
                           isSideChat: false, projectID: nil, sourceFile: source.sourceFile, isProjectless: true)
        var sample = Library()
        sample.sessions = [source, target, chat]
        sample.projects = [Project(path: path, agents: [.codex, .antigravity], sessions: [source, target])]
        store.library = sample
        let previousSearch = store.messageSearch
        defer {
            store.messageSearch = previousSearch
            store.sessionSearches[route] = nil
            store.sessionSearches[.chats] = nil
            store.language = original
            store.library = library
        }
        store.sessionSearches[route] = "  Map.swift "
        store.sessionSearches[.chats] = "地図"
        store.openListSearch(for: route)
        try expect(store.messageSearch?.text == "Map.swift" && store.messageSearch?.project == path,
                   "Project chat search carries over the current list query and project")
        store.openListSearch(for: .chats)
        try expect(store.messageSearch?.text == "地図" && store.messageSearch?.project == "" &&
                   store.sessionSearches[route] == "  Map.swift ",
                   "Standalone search stays scoped and leaves the project filter untouched")
        for language in AppLanguage.allCases {
            store.language = language
            let title = language.text("Untitled session")
            let query = SessionQuery(String(title.prefix(3)), in: language)
            store.sessionSearches[route] = title
            store.sessionSearches[.chats] = title
            try expect(target.displayTitle(in: language) == title && source.displayTitle(in: language) == source.title &&
                       store.searchSessions("untitled session").rows == [target, chat] &&
                       store.searchSessions(title).rows == [target, chat] && store.visibleSessions(for: route) == [target] &&
                       store.visibleSessions(for: .chats) == [chat] && sample.linkCandidates(for: source.id).filter(query.matches) == [target],
                       "The displayed name and original title must work across search surfaces in \(language)")
            if language != .english {
                store.language = .english
                try expect(title != Session.untitledTitle && store.searchSessions(title).rows.isEmpty &&
                           store.visibleSessions(for: route).isEmpty && store.visibleSessions(for: .chats).isEmpty,
                           "Changing the app language must invalidate translated matches even if the system locale is unchanged")
            }
        }
    }

    private static func checkLargeSearch(_ store: AppStore, library: Library, first: Session, second: Session) throws {
        var large = library
        // An orphan with the other agent's UUID must not inherit project membership.
        let orphan = Session(agent: first.agent, uuid: second.uuid, title: "Peer", roots: [],
                             updated: first.updated, archived: false, isChild: false, isSideChat: false,
                             projectID: nil, sourceFile: first.sourceFile)
        large.sessions.insert(orphan, at: 0)
        for index in 0..<1_000 {
            large.sessions.append(Session(agent: .codex, uuid: UUID().uuidString, title: "归档 \(index)", roots: [],
                                          updated: first.updated, archived: true, isChild: false, isSideChat: false,
                                          projectID: nil, sourceFile: first.sourceFile, isProjectless: true))
        }
        store.library = large
        defer { store.library = library }
        try expect(store.recentSessionsByAgent[first.agent] == [first] && large.searchSessions("peer") == [first],
                   "A shared UUID must not give another agent's orphan a place in the sidebar or recent sessions")
        let firstSearch = store.searchSessions("peer")
        let secondSearch = store.searchSessions("归档")
        guard let a = firstSearch.pending, let b = secondSearch.pending else {
            throw AppCheckFailure("A large sidebar search should leave the main thread")
        }
        store.finishSessionSearch(a, rows: [first])
        try expect(store.searchSessions("归档").pending == b && secondSearch.rows.isEmpty,
                   "A previous search must not replace the current request")
        let rows = large.searchSessions("归档")
        store.finishSessionSearch(b, rows: rows)
        try expect(rows == Array(large.sessions.suffix(1_000)) && store.searchSessions("归档").rows == rows &&
                   store.searchSessions("归档").pending == nil, "Preserve library order and archived matches")
        var checks = 0
        let cancelled = large.searchSessions(SessionQuery("归档"), isCancelled: { checks += 1; return checks > 100 })
        try expect(cancelled == nil, "A cancelled search must discard partial results")
        _ = store.searchSessions("peer")
        _ = store.searchSessions("")
        store.finishSessionSearch(a, rows: [first])
        try expect(store.searchSessions("peer").pending == a, "Clearing the query must discard late results")
        store.library = large
        let refreshed = store.searchSessions("peer")
        store.finishSessionSearch(a, rows: [first])
        try expect(refreshed.pending != a && store.searchSessions("peer").pending == refreshed.pending,
                   "A rescan with the same date must reject results from the old library")
    }

    private static func checkReadingDuringUpdates() throws {
        let id = UUID().uuidString
        var state = SessionTranscriptState(sessionID: id)
        let messages = (0..<72).map { Message(id: $0 * 3, isUser: $0.isMultiple(of: 2), text: String($0)) }
        let boundary = SessionTranscriptState.bandSize
        var consecutive = messages
        consecutive[boundary] = Message(id: messages[boundary].id, isUser: messages[boundary - 1].isUser, text: "More")
        try expect(SessionTranscriptState.turnInset(in: messages[...], before: boundary) == 8 &&
                   SessionTranscriptState.turnInset(in: messages[...], before: boundary + 1) == 8 &&
                   SessionTranscriptState.turnInset(in: consecutive[...], before: boundary) == 0 &&
                   SessionTranscriptState.turnInset(in: messages[boundary...], before: boundary) == 0,
                   "Only a speaker change adds space, including across bands and after showing earlier messages")
        let initial = Array(messages.prefix(40))
        state.didRead(initial)
        let earlier = initial.count - SessionTranscriptState.previewCount
        try expect(state.earlierCount == earlier, "The first read should show the normal preview")

        var resized = SessionTranscriptState(sessionID: UUID().uuidString)
        resized.didRead(initial)
        let visible = initial.dropFirst(earlier)
        let rendered = resized.measuredRange(in: visible)
        resized.reading.anchor = .init(messageID: initial[38].id, fraction: 0.53)
        resized.restoreReadingPosition()
        try expect(resized.measuredRange(in: visible) == rendered && rendered == earlier..<initial.count &&
                   resized.restoring == resized.reading.anchor,
                   "Resizing near the end must keep the same messages mounted, including their rich previews")

        var heavy = SessionTranscriptState(sessionID: UUID().uuidString)
        let exchange = [
            Message(id: 130, isUser: true, text: "What changed?"),
            Message(id: 131, isUser: false, text: String(repeating: "長", count: 4_096))
        ]
        let history = initial + exchange
        heavy.didRead(history)
        try expect(heavy.earlierCount == initial.count && heavy.pinnedID == nil,
                   "A large answer opens at the latest exchange without laying out its entire history")
        heavy.showEarlier()
        try expect(heavy.earlierCount == 0 && heavy.restoring?.messageID == exchange[0].id,
                   "Showing older messages keeps the start of the previous page visible")
        var linked = SessionTranscriptState(sessionID: UUID().uuidString)
        linked.didRead(history, jumpTo: initial[2].id)
        try expect(linked.earlierCount == 0 && linked.pinnedID == initial[2].id,
                   "A search match takes precedence over the latest exchange")
        try expect(linked.measuredRange(in: history[...]) == 0..<6,
                   "An older match must be measured with its neighbors without loading the whole transcript")
        try checkBookmarkBands(messages)

        for (count, row) in [(41, 23), (43, 30), (70, 33)] {
            let bookmark = SessionReading.Anchor(messageID: messages[row].id, fraction: 0.42)
            state.reading.anchor = bookmark
            let next = Array(messages.prefix(count))
            let appended = SessionTranscriptState.appends(next, to: state.entry?.messages)
            state.didRead(next, appended: appended)
            try expect(appended && state.pinnedID == nil && state.restoring == nil && state.earlierCount == earlier &&
                       state.reading.anchor == bookmark && state.entry?.messages.count == count,
                       "New replies must preserve the scroll view, first visible batch and current bookmark")
            state.didRead(next)
            try expect(state.pinnedID == nil && state.restoring == nil && state.earlierCount == earlier,
                       "An unchanged scan dropped earlier rows from the live preview")
        }

        var reopened = SessionTranscriptState(sessionID: id)
        try expect(reopened.earlierCount == 0 && reopened.reading.anchor == state.reading.anchor,
                   "Reopening must include a bookmark pushed outside the latest preview")
        let reply = messages[5].id
        reopened.didRead(messages, appended: true, jumpTo: reply, highlightTerms: ["5"])
        try expect(reopened.pinnedID == reply && reopened.restoring == .init(messageID: reply, fraction: 0) &&
                   reopened.reading.anchor == reopened.restoring,
                   "An explicit reply jump takes priority over preserving the viewport")
        let split = SessionTranscriptState(sessionID: id)
        try expect(split.reading.highlight?.terms == ["5"] && split.reading.highlight?.message.id == split.pinnedID,
                   "Switching between a single column and split view should keep the search marker")
        let overlapID = UUID().uuidString
        var compact = SessionTranscriptState(sessionID: overlapID)
        var wide = SessionTranscriptState(sessionID: overlapID)
        compact.didRead(messages, jumpTo: reply, highlightTerms: ["5"])
        wide.didRead(messages, jumpTo: reply, highlightTerms: ["5"])
        try expect(compact.reading.highlight?.terms == ["5"] && wide.reading.highlight?.terms == ["5"],
                   "Readers mounted before a shared visit finishes both need the marker")
        wide.didRead(messages, jumpTo: messages[6].id)
        try expect(wide.reading.highlight == nil, "An unrelated jump must clear the old search marker")
        var changedRole = messages
        changedRole[5] = Message(id: reply, isUser: true, text: messages[5].text)
        split.reading.reconcile(changedRole)
        try expect(split.reading.highlight == nil, "A reused row number with another author must not retain the marker")
        var replaced = messages
        replaced[2] = Message(id: messages[2].id, isUser: true, text: "Rewritten")
        try expect(!SessionTranscriptState.appends(replaced, to: initial) &&
                   !SessionTranscriptState.appends(initial, to: messages) &&
                   !SessionTranscriptState.appends(messages, to: []),
                   "Rewrites, truncations and first reads require a fresh layout")
        reopened.restoring = nil
        reopened.didRead(initial)
        try expect(reopened.restoring?.messageID == reply && reopened.earlierCount == 0,
                   "A shorter snapshot must still restore the surviving bookmark")
        reopened.restoring = nil
        reopened.didFail(CocoaError(.fileReadNoPermission))
        reopened.didRead(initial)
        try expect(reopened.restoring?.messageID == reply, "Retrying after an error must restore the reading position")

        let clip = NSClipView()
        let previous = reopened.alignment
        previous.clip = clip
        previous.clipY = clip.bounds.minY
        previous.pin = reopened.restoring
        reopened.restoring = nil
        try expect(previous.holding, "The restored position should be held until the reader moves")
        clip.setBoundsOrigin(NSPoint(x: 0, y: 240))
        try expect(previous.holding, "Remeasuring earlier rows can move the clip without a user scroll")
        previous.userScrolled(in: NSClipView())
        try expect(previous.holding, "An outgoing reader must not release the new reader's bookmark")

        // A long lazy prefix can shrink past the current scroll position in
        // the very first frame after a trackpad gesture over a table.
        let viewport = NSClipView(frame: CGRect(x: 0, y: 0, width: 500, height: 600))
        viewport.documentView = NSView(frame: CGRect(x: 0, y: 0, width: 500, height: 12_000))
        let position = SessionTranscriptState.Position()
        position.clip = viewport
        position.pin = .init(messageID: reply, fraction: 0)
        position.rowY = 10_000
        viewport.scroll(to: CGPoint(x: 0, y: 10_070))
        position.userScrolled(in: viewport)
        let row = CGRect(x: 0, y: 7000, width: 500, height: 500)
        let bottom = CGRect(x: 0, y: 8400, width: 500, height: 600)
        try expect(!position.holding && position.origin(for: row, in: bottom, documentHeight: 9000) == 7070,
                   "A shorter document must preserve the 70-point scroll from the match, not jump to the end")
        try expect(position.origin(for: row, in: bottom, documentHeight: 12_000) == nil,
                   "A new scroll position inside the document must not be mistaken for clamping")
        var rewritten = initial
        rewritten[5] = Message(id: 1000, isUser: false, text: "Replacement")
        reopened.didRead(rewritten)
        try expect(reopened.reading.anchor == nil && reopened.pinnedID == nil && reopened.restoring == nil &&
                   reopened.alignment !== previous && !reopened.alignment.holding && reopened.alignment.pin == nil,
                   "A deleted bookmark must release its clip even when the transcript length is unchanged")
        let fresh = SessionReading.Anchor(messageID: rewritten[8].id, fraction: 0.6)
        reopened.reading.anchor = fresh
        try expect(SessionTranscriptState(sessionID: id).restoring == fresh,
                   "The next bookmark must survive reopening after a rewrite")
    }

    private static func checkBookmarkBands(_ messages: [Message]) throws {
        let id = UUID().uuidString
        let size = SessionTranscriptState.bandSize
        let bookmark = size - 1
        var original = SessionTranscriptState(sessionID: id)
        original.didRead(messages, jumpTo: messages[bookmark].id)
        var reopened = SessionTranscriptState(sessionID: id)
        let initial = reopened.measuredRange(in: messages[...])
        try expect(original.bandOffset == 0 && reopened.bandOffset == 1 &&
                   initial.lowerBound == bookmark && initial.contains(bookmark + 3),
                   "Reopening must align the band to the bookmark's array index even with sparse message IDs")

        let boundary = bookmark + size
        let jumped = reopened.jump(to: messages[boundary - 1], terms: [])
        try expect(jumped && reopened.bandOffset == 1 && reopened.measuredRange(in: messages[...]).contains(boundary),
                   "A jump to the last row must keep the next band visible without moving the boundary")
        reopened.reading.anchor = .init(messageID: messages[boundary + 1].id, fraction: 0.4)
        reopened.restoreReadingPosition()
        let resized = reopened.measuredRange(in: messages[...])
        try expect(reopened.bandOffset == 1 && resized.lowerBound == boundary && resized.contains(boundary + 4),
                   "Reflow must keep the mounted bands and avoid measuring the band above the bookmark")
    }

    private static func checkHomeNavigation() throws {
        let suite = "io.github.idealstarry.concertino.home." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home))
        var source = Profile()
        source.available = true
        try expect(store.usesHomeRoute && store.route == .insights && store.layout(hasServers: false).hasEntry(for: .insights),
                   "An empty installation needs a reachable home page")
        store.library.profiles[.antigravity] = source
        try expect(store.route == .profile(.antigravity) && !store.canGoBack,
                   "The first detected client should replace the initial fallback without adding history")
        store.library.profiles[.codex] = source
        try expect(store.route == .profile(.codex) && !store.canGoBack,
                   "Codex takes priority at home regardless of discovery order")
        store.select(.profile(.antigravity))
        store.applyScannedLibrary(store.library)
        try expect(store.route == .profile(.antigravity) && store.homeRoute == .profile(.codex),
                   "A rescan must respect the explicitly selected client")
        store.openWorkTimeline()
        store.library.profiles[.antigravity] = nil
        try expect(store.route == .insights && !store.canGoBack,
                   "A removed client cannot remain in the return path from Insights")
        store.openHome()
        try expect(store.usesHomeRoute && store.route == .profile(.codex), "Open resolves the current available client")
        store.library.profiles.removeAll()
        try expect(store.route == .insights && !store.canGoBack,
                   "Losing the last client should leave Insights available")
        store.select(.insights)
        store.library.profiles[.codex] = source
        try expect(!store.usesHomeRoute && store.route == .insights && store.homeRoute == .profile(.codex),
                   "Choosing Insights during discovery must keep it visible when a client arrives")
    }

    static func run() throws {
        try ProjectOrganizationChecks.run()
        try checkHomeNavigation()
        try checkQuitConfirmation()
        try checkInitialWindowSize()
        try checkWideLayout()
        try checkColumns()
        try checkMetadata()
        try checkReadingDuringUpdates()
        let path = "/Projects/Example"
        let root = URL(fileURLWithPath: path)
        let project = UUID().uuidString.lowercased()
        let codex = Session(agent: .codex, uuid: UUID().uuidString.lowercased(), title: "Source", roots: [path],
                            updated: Date(), archived: false, isChild: false, isSideChat: false,
                            projectID: nil, sourceFile: root, codexDirectory: path)
        var other = Session(agent: .antigravity, uuid: UUID().uuidString.lowercased(), title: "Peer", roots: [path],
                            updated: Date(), archived: false, isChild: false, isSideChat: false,
                            projectID: project, sourceFile: root, antigravityOrigin: .desktop)
        try expect(codex.desktopDestination(in: .english)?.url.absoluteString == "codex://threads/" + codex.uuid &&
                   other.desktopDestination(in: .english)?.url.absoluteString == "antigravity://open?project=" + project,
                   "Desktop actions must target the original Codex thread or Antigravity project")
        let id = SessionPair(codex.id, other.id)
        let suite = "io.github.idealstarry.concertino.check." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults)
        store.sessionListWidth = 332.5
        try expect(AppStore(defaults: defaults).sessionListWidth == 332.5, "Restore the chosen session divider after reopening")
        store.sessionListWidth = nil
        try expect(defaults.object(forKey: "sessionListWidth") == nil, "A double click should restore automatic sizing")
        var library = Library()
        library.sessions = [other, codex]
        library.projects = [Project(path: path, agents: [.codex, .antigravity], sessions: library.sessions)]
        for agent in Agent.allCases { library.profiles[agent, default: Profile()].available = true }
        store.library = library
        store.openProject(path)
        try expect(store.route == .ensemble(path) && store.ensemble.run == nil,
                   "The project card opens Ensemble without dispatching or starting a separate handoff")
        store.openHome()
        let route = Route.project(path)
        try expect(store.searchSessions("Peer").rows.map(\.id) == [other.id] && store.searchSessions("Peer").pending == nil
                   && store.searchSessions("Source").rows.map(\.id) == [codex.id] && store.searchSessions("").rows.isEmpty,
                   "Sidebar search must follow the current query")
        try checkLocalizedSearch(store, source: codex)
        try checkLargeSearch(store, library: library, first: other, second: codex)
        try expect(store.sessionList(for: route).rows.count == 2, "Initial project list")
        store.library = Library(refreshed: library.refreshed)
        try expect(store.searchSessions("Source").rows.isEmpty && store.sessionList(for: route).rows.isEmpty,
                   "A replacement library must invalidate lists and search even at the same timestamp")
        store.library = library
        try expect(LibraryView.Page.root(.ensemble(path)).quotaAgents == Set(Agent.allCases)
                   && LibraryView.Page.root(.groups(nil)).quotaAgents == Set(Agent.allCases)
                   && LibraryView.Page.root(.profile(.codex)).quotaAgents == [.codex]
                   && LibraryView.Page.root(.profile(.antigravity)).quotaAgents == [.antigravity]
                   && LibraryView.Page.root(route).quotaAgents.isEmpty
                   && LibraryView.Page.root(.chats).quotaAgents.isEmpty
                   && LibraryView.Page.root(.insights).quotaAgents.isEmpty
                   && LibraryView.Page.session(other.id, depth: 1).quotaAgents.isEmpty,
                   "Refreshing the current page would trigger an unrelated quota query")

        try expect(Route.insights.sectionTitle == "Insights" &&
                   Agent.allCases.allSatisfy { Route.profile($0).sectionTitle == "Usage" },
                   "Each client shares the Usage heading while Insights has its own")
        try expect(ProductInfo.menuPages == [.about, .updates, .changes, .licenses, .settings],
                   "Manual update checks coexist with offline release notes")
        try expect(ProductInfo.about.panelTitle == "About" && ProductInfo.about.rawValue == "About Concertino",
                   "The About panel and application menu have different labels")
        let day = ISO8601DateFormatter().date(from: "2026-12-13T00:00:00Z")!
        try expect(AboutView.releaseLine(for: day, in: .english) == "Released Dec 13, 2026",
                   "The release day must be independent of the local timezone")
        for language in AppLanguage.allCases {
            let item = ProductInfo.settings.menuItem(lang: language, action: NSSelectorFromString("showInfo:"))
            try expect(item.title == language.text("Settings") + "…" && item.keyEquivalent == ","
                       && item.image == nil && item.representedObject as? ProductInfo == .settings,
                       "Settings lost its text-only menu item or shortcut")
            #if compiler(>=6.4)
            if #available(macOS 27, *) {
                try expect(item.preferredImageVisibility == .hidden, "Automatic images are enabled for Settings")
            }
            #endif
        }
        store.libraryVisible = true
        store.select(route, recordHistory: true)
        store.show(codex)
        store.show(other)
        let savedTrail = store.trail
        let savedHistory = store.routeHistory
        for page in ProductInfo.menuPages {
            store.openProductPage(page)
            try expect(store.productPage == page && store.canGoBack && !store.contentVisible,
                       "A product page did not suspend the covered content")
            store.back()
            try expect(store.contentVisible && store.route == route && store.trail == savedTrail
                       && store.routeHistory == savedHistory, "Back consumed the underlying conversation history")
        }
        store.openSettings(.appearance)
        store.openProductPage(.licenses)
        let request = store.updateRequest
        defaults.set("beta", forKey: "appUpdateChannel")
        try expect(store.updateRequest == request, "Legacy preferences must not initiate update requests")
        store.openProductPage(.updates)
        try expect(store.updateRequest == request + 1 && store.productPage == .updates,
                   "An explicit menu command starts exactly one check")
        store.openProductPage(.changes)
        try expect(store.productPage == .changes && store.updateRequest == request + 1,
                   "Opening What’s New reads the bundled notes without checking for updates")
        store.back()
        try expect(store.trail == savedTrail && store.productPage == nil && store.settingsTab == .appearance,
                   "The product menu built a second history or reset Settings")
        store.openProductPage(.about)
        store.select(.insights)
        try expect(!store.canGoBack && store.contentVisible, "Sidebar navigation left the product page open")
        store.openSettings(.sources)
        store.openSearchResult(other)
        try expect(store.productPage == nil, "A search result opened underneath Settings")
        store.openHome()
        store.libraryVisible = false
        store.select(route)
        store.syncSplitSelection(isSplit: false)
        try expect(store.trail.isEmpty, "A compact launch should start with the list")
        store.syncSplitSelection(isSplit: true)
        store.syncSplitSelection(isSplit: false)
        try expect(store.trail == [other.id], "Narrowing lost the implicit first-row selection")
        store.back()
        store.syncSplitSelection(isSplit: true)
        var reordered = library
        reordered.sessions.reverse()
        reordered.projects = [Project(path: path, agents: [.codex, .antigravity], sessions: reordered.sessions)]
        store.applyScannedLibrary(reordered)
        try expect(store.splitSelection(for: route, in: store.visibleSessions(for: route))?.id == other.id,
                   "A library rescan replaced the open transcript with the newest session")
        store.openSearchResult(codex)
        store.back()
        try expect(store.trail.isEmpty && store.selectedSessions[route] == other.id,
                   "Back from global search forgot the previous conversation")
        var archived = library
        for i in archived.sessions.indices { archived.sessions[i].archived = true }
        archived.projects = [Project(path: path, agents: [.codex, .antigravity], sessions: archived.sessions)]
        store.applyScannedLibrary(archived)
        let hidden = store.sessionList(for: route)
        try expect(hidden.total == 2 && hidden.rows.isEmpty && hidden.summary(in: .english) == "Hidden by filters"
                   && hidden.emptyReason == .filtered && store.sessionList(for: .chats).emptyReason == .empty,
                   "Archived-only projects were indistinguishable from an empty library")
        store.sessionSearches[route] = " missing "
        try expect(store.sessionList(for: route).emptyReason == .noMatches, "Unrelated results should not offer to remove filters")
        store.sessionSearches[route] = "  " + other.uuid + "\n"
        try expect(store.sessionList(for: route).emptyReason == .filtered, "A pasted session ID lost its hidden match")
        store.showAllSessions(for: route)
        let found = store.sessionList(for: route)
        try expect(found.rows.map(\.id) == [other.id] && found.summary(in: .english) == "1 session"
                   && found.total == 2 && store.sessionFilters[.chats] == nil,
                   "Revealing sessions changed another list or discarded the search")
        store.sessionSearches[route] = "    "
        try expect(store.visibleSessions(for: route).count == 2, "A whitespace-only query hid all sessions")
        store.sessionSearches[route] = "Peer"
        store.sessionFilters[.chats] = SessionFilter(includesAntigravityCLI: true)
        store.resetSessionFilter(for: route)
        try expect(store.sessionFilter(for: route) == SessionFilter() && store.sessionSearches[route] == "Peer"
                   && store.sessionFilter(for: .chats).includesAntigravityCLI && store.visibleSessions(for: route).isEmpty,
                   "Resetting filters must restore defaults without clearing the query or another route")
        store.sessionFilters[.chats] = nil
        store.sessionSearches[route] = nil
        archived.sessions[0].archived = false
        archived.projects = [Project(path: path, agents: [.codex, .antigravity], sessions: archived.sessions)]
        store.applyScannedLibrary(archived)
        try expect(store.sessionList(for: route).summary(in: .english) == "1 session",
                   "The project tile counted a hidden transcript as visible")
        store.openHome()
        store.select(route, recordHistory: true)
        store.applyScannedLibrary(Library())
        try expect(store.route == .insights && store.route == store.homeRoute && !store.canGoBack,
                   "Removing the last project and source should return to Insights without a stale history entry")
        store.library = library
        try crossProjectNavigation(store, library: library)
        store.select(route)
        store.syncSplitSelection(isSplit: true)
        store.selectedSessions[route] = codex.id
        store.showLinked(other, from: codex)
        try expect(store.trail == [codex.id, other.id] && store.navigationDirection == .forward, "Split selection did not enter history")
        store.back()
        try expect(store.trail.isEmpty && store.selectedSessions[route] == codex.id && !store.canGoBack
                   && store.navigationDirection == .back,
                   "Returning to split view switched to the first row")
        store.showLinked(other, from: codex)
        store.syncSplitSelection(isSplit: false)
        store.back()
        try expect(store.trail == [codex.id], "A narrower window should restore the original detail")
        store.showLinked(other, from: codex)
        store.showLinked(codex, from: other)
        try expect(store.trail == [codex.id], "Revisiting the caller created a navigation cycle")
        store.back()
        try expect(store.trail.isEmpty && store.selectedSessions[route] == nil, "Compact back should reach the list")

        var state = SessionTranscriptState(sessionID: codex.id)
        let messages = (0..<40).map { Message(id: $0 * 3, isUser: $0.isMultiple(of: 2), text: String($0)) }
        state.didRead(messages)
        let anchor = SessionReading.Anchor(messageID: 66, fraction: 0.65)
        state.reading.anchor = anchor
        state.didRead(messages + [Message(id: 120, isUser: false, text: "new")])
        try expect(!state.reading.expanded, "A normal refresh unnecessarily expanded the transcript")
        state.didRead(messages + [120, 123, 126].map { Message(id: $0, isUser: false, text: "new") })
        var reopened = SessionTranscriptState(sessionID: codex.id)
        let peer = SessionTranscriptState(sessionID: other.id)
        try expect(reopened.reading.expanded && reopened.reading.anchor == anchor && peer.reading.anchor == nil,
                   "New replies hid the reading position or another agent inherited it")
        reopened.didFail(CocoaError(.fileReadNoPermission))
        try expect(reopened.reading.anchor == anchor, "A failed refresh should keep the bookmark")
        SessionTranscriptState.retain(sessions: [:])
        try expect(SessionTranscriptState(sessionID: codex.id).entry == nil, "Removed sources must release cached transcripts")
        reopened.didRead(messages.filter { $0.id != 66 })
        try expect(reopened.reading.anchor == nil && reopened.reading.expanded, "Restoration targeted a missing message")

        func status(_ link: ProjectLinkStatus = .connected, desktop: DesktopProjectConnection? = nil,
                    turns: [AgentLoopRecord] = []) -> SessionContinuation {
            let pair = IndexedSessionPair(id, sessionsByID: [codex.id: codex, other.id: other])!
            return SessionContinuation(pair: pair, connections: [path: desktop ?? .connected(project)],
                                       links: [path: link], turns: turns)
        }
        try expect(status() == .desktop && other.clientName == "Antigravity Desktop", "Missing two-way desktop handoff")
        try expect(status().title == nil && status().detail == nil,
                   "A ready desktop pair should not repeat its connection status in the linked list")
        try expect(status(.waitingForClients).title != nil && status(desktop: .offline(project)).detail != nil,
                   "Removing the ready label must keep connection diagnostics visible")
        try expect(status(.hookIssue(.needsTrust)) == .client(path, .hookIssue(.needsTrust))
                   && status(.waitingForClients) == .client(path, .waitingForClients)
                   && status(.otherBuild(.antigravity)) == .client(path, .otherBuild(.antigravity)),
                   "A configured sidecar alone is not a ready pair")
        try expect(status(desktop: .offline(project)) == .project(path, "Offline")
                   && status(desktop: .connected("wrong")) == .differentProject,
                   "Do not recommend another project's connection")
        let turn = AgentLoopRecord(id: "turn", requestID: "request", direction: .antigravityToCodex,
                                   phase: .deliveryUnconfirmed, surface: "desktop", callerURI: other.link.absoluteString,
                                   targetURI: codex.link.absoluteString, projectPath: path, promptPreview: nil,
                                   model: nil, error: nil, startedAt: .now, updatedAt: .now)
        try expect(status(turns: [turn]) == .retry("request"), "Unknown delivery must not suggest a new send")
        try expect(status(turns: [turn]).title != nil, "A pending retry must remain visible")
        other.antigravityOrigin = nil
        try expect(status() == .sourceUnknown && other.desktopDestination(in: .english) == nil, "An unresolved surface was treated as Desktop")
        other.antigravityOrigin = .cli
        try expect(status(desktop: .missing) == .cli && other.originalLink == nil && !other.canLink,
                   "A CLI-only target was advertised as a two-way desktop pairing")
        try expect(status(desktop: .missing).title != nil, "The CLI direction limit must remain visible")
        var cli = codex
        cli.isCodexCLI = true
        try expect(cli.clientName == "Codex CLI" && !cli.canLink, "Codex CLI identity was hidden")
        var headless = codex
        headless.isHeadlessExec = true
        try expect([cli, headless, other].allSatisfy { $0.desktopDestination(in: .english) == nil },
                   "CLI and headless work must not offer desktop actions")
    }

    private static func crossProjectNavigation(_ store: AppStore, library: Library) throws {
        let a = "/Work/A/Design/JP", b = "/Work/B/Design/JP"
        let original = Session(agent: .codex, uuid: UUID().uuidString.lowercased(), title: "Original", roots: [a, b],
                               updated: Date(), archived: false, isChild: false, isSideChat: false,
                               projectID: nil, sourceFile: URL(fileURLWithPath: a))
        let found = Session(agent: .codex, uuid: UUID().uuidString.lowercased(), title: "Found", roots: [b],
                            updated: Date(), archived: false, isChild: false, isSideChat: false,
                            projectID: nil, sourceFile: URL(fileURLWithPath: b))
        var snapshot = library
        snapshot.sessions += [original, found]
        // Match LocalIndex's source counts so a rescan keeps both Usage pages available.
        for agent in Agent.allCases {
            snapshot.profiles[agent, default: Profile()].sessions = snapshot.sessions.filter {
                $0.agent == agent && !$0.isChild
            }.count
        }
        snapshot.projects += [Project(path: b, agents: [.codex], sessions: [found, original]),
                              Project(path: a, agents: [.codex], sessions: [original])]
        store.library = snapshot
        defer { store.library = library; store.openHome() }
        try expect(store.sessionProject(for: found, route: .profile(.codex)) == b &&
                   store.sessionProject(for: original, route: .profile(.codex)) == nil &&
                   store.sessionProject(for: original, route: .project(a)) == a,
                   "Usage must expose project tools only for sessions with unambiguous ownership")
        try expect(store.projectLabel(for: a) == "A/Design/JP" && store.projectLabel(for: b) == "B/Design/JP"
                   && store.projectLabel(for: library.projects[0].path) == library.projects[0].name,
                   "Repeated project names need a distinguishing folder while unique names should stay short")
        let route = Route.project(a)
        store.select(route)
        store.syncSplitSelection(isSplit: true)
        try expect(store.searchResultContext(for: original, in: .english) == "A/Design/JP"
                   && store.searchResultContext(for: found, in: .english) == "B/Design/JP",
                   "Search should identify the same project the result opens")
        store.openSearchResult(found)
        try expect(store.route == .project(b) && store.trail.last == found.id,
                   "A search result from another project left the sidebar on the old project")
        store.applyScannedLibrary(snapshot)
        store.back()
        try expect(store.route == route && store.trail.isEmpty && store.selectedSessions[route] == original.id,
                   "Returning from a search lost a multi-folder chat's original project")
        store.sessionSearches[route] = "missing"
        var filter = SessionFilter()
        filter.status = .archived
        store.sessionFilters[route] = filter
        try expect(store.sessionList(for: route, treeFilter: SessionFilter()).summary(in: .english) == "1 session"
                   && store.sessionList(for: route).emptyReason == .noMatches && store.sessionFilter(for: route) == filter
                   && store.sessionSearches[route] == "missing",
                   "The tree counts default visible sessions independently of the reader's filters and search")
        store.sessionSearches[route] = nil
        store.sessionFilters[route] = nil

        store.openHome()
        try expect(store.route == .profile(.codex)
                   && store.recentSessionsByAgent[.codex]?.contains(where: { $0.id == found.id }) == true,
                   "The default Usage page must offer the conversation before it can be opened")
        store.show(found, fromProfile: true)
        store.applyScannedLibrary(snapshot)
        try expect(store.trail == [found.id], "A rescan must keep the conversation opened from the default page")
        store.back()
        try expect(store.usesHomeRoute && store.route == .profile(.codex) && !store.canGoBack,
                   "A chat opened on launch should return to the default Usage page")

        store.select(.profile(.codex))
        store.show(found, fromProfile: true)
        store.openSearchResult(library.sessions[0])
        try expect(store.route == .project(library.projects[0].path),
                   "Opening a search result from a Usage transcript kept the wrong sidebar selection")
        store.applyScannedLibrary(snapshot)
        store.back()
        try expect(store.route == .profile(.codex) && store.trail == [found.id],
                   "Back should return to the transcript in Usage")
        store.back()
        try expect(store.route == .profile(.codex) && !store.usesHomeRoute && !store.canGoBack,
                   "A chat opened in Usage should return to Usage")

        guard let peer = store.recentSessionsByAgent[.antigravity]?.first else {
            throw AppCheckFailure("Antigravity Usage should offer the peer conversation")
        }
        store.select(.profile(.antigravity))
        store.show(peer, fromProfile: true)
        store.applyScannedLibrary(snapshot)
        try expect(store.trail == [peer.id], "A rescan lost the conversation opened from Antigravity Usage")
        store.back()
        try expect(store.route == .profile(.antigravity) && store.homeRoute == .profile(.codex) && !store.canGoBack,
                   "Back must return to the selected client's Usage even when another client is the default")
        store.show(peer, fromProfile: true)
        store.applyScannedLibrary(Library())
        try expect(store.usesHomeRoute && store.route == .insights && !store.canGoBack,
                   "When the source and conversation disappear together, back must not retain a missing Usage page")
    }
}

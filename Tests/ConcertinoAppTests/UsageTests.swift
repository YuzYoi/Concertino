import AppKit
import SwiftUI
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif
@testable import ConcertinoCore

enum UsageChecks {
    @MainActor static func menuReopen() throws {
        var request = AppStore.QuotaRequest.idle
        try expect(request.begin(fromMenu: false) && request == .checking,
                   "An automatic check must leave the menu refresh button available")
        try expect(!request.begin(fromMenu: true) && request == .menu,
                   "A click joins the automatic request without fetching the same quota twice")
        try expect(!request.begin(fromMenu: false) && !request.begin(fromMenu: true) && request == .menu,
                   "A later automatic check cannot hide an ongoing manual refresh")
        request = .idle
        try expect(request.begin(fromMenu: true) && request == .menu, "Start a fresh check after completion")
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
                                           targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        func presents(active: Bool = false, visible: Bool = false) -> Bool {
            UsageMenu.shouldOpenOnReopen(hasVisibleWindows: visible, active: active, event: event)
        }
        try expect(!presents() && presents(active: true), "An inactive background reopen must not start menu tracking")
        event.setParam(NSAppleEventDescriptor(boolean: true), forKeyword: AEKeyword(kAEApplicationActivationExpected))
        try expect(presents() && !presents(visible: true), "An intentional reopen should present the menu only without a window")
        event.setParam(NSAppleEventDescriptor(boolean: false), forKeyword: AEKeyword(kAEApplicationActivationExpected))
        try expect(!presents(active: true), "An explicitly nonactivating reopen popped the menu")
        try panelAppearance()
        try panelCommands()
        try agentIcons()
        try usageTrack()
        try compactQuotaRing()
        try quotaMenu()
    }

    @MainActor private static func compactQuotaRing() throws {
        // The subscription list uses the smallest ring. A transparent tint leaves
        // the label distinguishable from the track by alpha in both appearances.
        let diameter: CGFloat = 42, lineWidth: CGFloat = 4, scale: CGFloat = 2
        let center = diameter * scale / 2
        for language in AppLanguage.allCases {
            for percent in [99.9, 100, 99, 0.1] {
                let ring = QuotaRing(percent: percent, tint: .clear, diameter: diameter, lineWidth: lineWidth)
                    .environment(\.appLanguage, language)
                let renderer = ImageRenderer(content: ring)
                renderer.scale = scale
                guard let image = renderer.cgImage else { throw AppCheckFailure("Missing compact quota ring") }
                let pixels = NSBitmapImageRep(cgImage: image)
                var radius: CGFloat = 0
                for x in 0..<image.width {
                    for y in 0..<image.height where (pixels.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 {
                        radius = max(radius, hypot(CGFloat(x) + 0.5 - center, CGFloat(y) + 0.5 - center) / scale)
                    }
                }
                try expect(radius > 0 && radius <= (diameter - lineWidth) / 2 - 2,
                           "Keep the compact quota label visible and clear of the stroke in \(language)")
            }
        }
    }

    // Exercise the real panel without putting a test window on the desktop.
    @MainActor static func panel(_ menu: UsageMenu, _ popup: NSMenu) throws -> UsageControlsPanel {
        _ = NSApplication.shared
        let button = NSRect(x: 600, y: 800, width: 28, height: 28)
        let screen = NSRect(x: 0, y: 0, width: 1280, height: 800)
        guard let panel = menu.preparePanel(popup, button: button, screen: screen),
              let content = panel.contentView as? UsageMenuContent,
              let layer = content.layer else {
            throw AppCheckFailure("Missing menu panel or background")
        }
        try checkPanelColors(content)
        try expect(content.subviews == content.rows && panel.alphaValue == 1 && !panel.isOpaque,
                   "Keep the menu rows opaque without a glass or blur layer behind them")
        try expect(layer.masksToBounds && layer.cornerRadius == 13 && layer.cornerCurve == .continuous &&
                   panel.frame.width == MenuQuotaGroup.width && panel.frame.maxY == 798,
                   "Keep the panel clipped to its rounded shadow and clear of the menu bar")
        try expect(menu.preparePanel(popup, button: button, screen: screen) == nil, "Avoid duplicate panels")
        return panel
    }

    @MainActor private static func checkPanelColors(_ content: UsageMenuContent) throws {
        let styles: [NSAppearance.Name] = [.aqua, .darkAqua]
        let expected = NSApp.effectiveAppearance.bestMatch(from: styles)
        guard let fill = content.layer?.backgroundColor,
              let rgb = NSColor(cgColor: fill)?.usingColorSpace(.sRGB) else {
            throw AppCheckFailure("Missing menu surface color")
        }
        let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
        try expect(content.effectiveAppearance.bestMatch(from: styles) == expected &&
                   content.rows.flatMap(\.subviews).allSatisfy { $0.effectiveAppearance.bestMatch(from: styles) == expected } &&
                   components.allSatisfy { expected == .darkAqua ? $0 < 0.2 : $0 > 0.99 },
                   "The panel and its controls must follow the app appearance")
        try expect(fill.alpha == 1, "The menu background must stay fully opaque in every appearance")
    }

    @MainActor private static func panelAppearance() throws {
        let app = NSApplication.shared
        let original = app.appearance
        defer { app.appearance = original }
        app.appearance = AppAppearance.dark.native
        let suite = "io.github.idealstarry.concertino.menu-appearance." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex())
        let menu = UsageMenu(store: store) {}
        let window = try panel(menu, menu.makeMenu())
        defer { window.close() }
        guard let content = window.contentView as? UsageMenuContent else { throw AppCheckFailure("Missing rows") }
        for mode in [AppAppearance.light, .dark, .system] {
            app.appearance = mode.native
            window.displayIfNeeded()
            try checkPanelColors(content)
        }
    }

    @MainActor private static func panelCommands() throws {
        let suite = "io.github.idealstarry.concertino.tracking." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex())
        var sheet = false
        var events: [String] = []
        weak var active: UsageMenu?
        let menu = UsageMenu(store: store, canNavigate: { !sheet }, quit: {
            events.append(active?.panel == nil ? "quit" : "early quit")
        }) {
            events.append(active?.panel == nil ? "window" : "early navigation")
        }
        active = menu
        func command(_ key: String, _ code: UInt16) throws {
            let window = try panel(menu, menu.makeMenu())
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: code),
                  window.contentView?.performKeyEquivalent(with: event) == true else {
                throw AppCheckFailure("Missing panel shortcut")
            }
        }
        try command(",", 43)
        try expect(events == ["window"] && store.productPage == .settings, "Open once after dismissing the panel")
        events.removeAll()
        store.closeProductPage()
        sheet = true
        try command(",", 43)
        try expect(events == ["window"] && store.productPage == nil, "Keep the attached sheet and its page in place")
        try command("q", 12)
        try panel(menu, menu.makeMenu()).cancelOperation(nil)
        try expect(events == ["window", "quit"] && menu.panel == nil, "Escape must dismiss without replaying Quit")
    }

    @MainActor private static func agentIcons() throws {
        try expect(Agent.codex.name == "Codex" && PersonalApp.chatGPT.name == "ChatGPT" &&
                   SiteIcons.images["chatgpt"]?.isValid == true,
                   "Keep Codex usage, the ChatGPT app and website identities independent")

        // Equal widths make the solid mark look heavier. Include antialiased edges
        // when comparing how much of each identically sized frame is painted.
        for size in AgentIcon.Size.allCases {
            let side = Int(size.rawValue * 2)
            func measure(_ agent: Agent) throws -> (width: Int, area: CGFloat) {
                let renderer = ImageRenderer(content: AgentIcon(agent: agent, size: size))
                renderer.scale = 2
                guard let image = renderer.cgImage, image.width == side, image.height == side else {
                    throw AppCheckFailure("Unexpected agent icon frame")
                }
                let pixels = NSBitmapImageRep(cgImage: image)
                var area: CGFloat = 0, squaredAlpha: CGFloat = 0, peak: CGFloat = 0
                var first = side, last = -1
                for x in 0..<side {
                    for y in 0..<side {
                        let alpha = pixels.colorAt(x: x, y: y)?.alphaComponent ?? 0
                        area += alpha
                        squaredAlpha += alpha * alpha
                        peak = max(peak, alpha)
                        if alpha > 0.25 {
                            first = min(first, x)
                            last = max(last, x)
                        }
                    }
                }
                try expect(first <= last && first > 0 && last < side - 1, "Keep the complete agent mark visible")
                try expect(abs(first + last + 1 - side) <= 1, "Center the agent mark in its frame")
                // Normalize by the template tint. A second resize spreads ink into
                // translucent pixels, especially along the thin Codex outline.
                try expect(squaredAlpha > 0.76 * area * peak, "Avoid resampling the \(agent) outline at \(size) size")
                return (last - first + 1, area)
            }
            let outline = try measure(.codex)
            let solid = try measure(.antigravity)
            try expect(solid.width < outline.width && (0.85...1.15).contains(solid.area / outline.area),
                       "Keep Antigravity slightly narrower and balance the painted area at \(size) size")
        }
    }

    @MainActor private static func usageTrack() throws {
        // Use the actual 46 pt menu column. Previously a small positive
        // balance was drawn as an upright sliver outside the track.
        for scale: CGFloat in [1, 2] {
            func fill(_ fraction: Double) throws -> Set<Int> {
                let renderer = ImageRenderer(content: UsageTrack(fraction: fraction, tint: .red)
                    .frame(width: 46).environment(\.displayScale, scale))
                renderer.scale = scale
                guard let image = renderer.cgImage else { throw AppCheckFailure("Missing usage track") }
                let pixels = NSBitmapImageRep(cgImage: image)
                var ink = Set<Int>()
                for y in 0..<image.height {
                    for x in 0..<image.width where (pixels.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
                        ink.insert(y * image.width + x)
                    }
                }
                return ink
            }
            let empty = try fill(0), dot = try fill(0.01), half = try fill(0.5), full = try fill(1)
            let diameter = Int(5 * scale), width = Int(46 * scale)
            let columns = Set(dot.map { $0 % width })
            try expect(empty.isEmpty && columns == Set(0..<diameter) && !dot.contains(0) &&
                       dot.contains(diameter / 2) && dot.contains(width * (diameter / 2)),
                       "Zero has no fill and the smallest positive reading has a round cap")
            let boundary = try fill(5.0 / 46), overflow = try fill(1.1)
            try expect(boundary == dot && dot.isSubset(of: half) && half.isSubset(of: full) &&
                       half.map { $0 % width }.max() == width / 2 - 1 && full == overflow,
                       "Grow the fill in place without exceeding either end of the track")
        }
    }

    @MainActor private static func quotaMenu() throws {
        let now = Date()
        func sample(_ minutes: Int, _ used: Double, _ reset: TimeInterval?, group: String = "") -> Quota {
            Quota(minutes: minutes, usedPercent: used, resets: reset.map { now.addingTimeInterval($0) },
                  observed: now.addingTimeInterval(-10), group: group)
        }
        let suite = "io.github.idealstarry.concertino.menu." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults, localIndex: LocalIndex())
        let weekly = sample(10080, 7, 216000)
        let recent = sample(300, 0, 1)
        let expired = sample(300, 5, 0)
        let monthly = sample(43200, 100, nil)
        let daily = sample(1440, 25, 3600)
        let oldDaily = Quota(minutes: 1440, usedPercent: 80, resets: now.addingTimeInterval(14400),
                             observed: now.addingTimeInterval(-400))
        let mixed = [monthly, oldDaily, daily, expired, sample(0, 20, 1), sample(Int.max, 20, 1)]
        try expect(Quota.currentWindows([monthly], at: now) == [monthly] &&
                   Quota.currentWindows(mixed, at: now) == [daily, monthly] &&
                   Quota.currentWindows([oldDaily, sample(1440, 100, 0)], at: now).isEmpty,
                   "Use reported periods, without phantom weekly slots or stale replacement balances")
        var opened: [Route?] = []
        var quits = 0
        let menu = UsageMenu(store: store, quit: { quits += 1 }) { opened.append(store.route) }
        let clean = menu.makeMenu()
        try expect(clean.items.filter({ !$0.isHidden }).count == 1 &&
                   clean.items.first?.view is NSHostingView<MenuFooter> &&
                   clean.items.first(where: { $0.keyEquivalent == "r" })?.isEnabled == false,
                   "a clean installation must not imply that a provider is connected")
        try expect(store.route == .insights && store.homeRoute == .insights && !store.canGoBack,
                   "Without detected clients the initial page is Insights")
        store.openSettings(.general)
        clean.performActionForItem(at: 0)
        try expect(opened == [.insights] && store.productPage == nil && !store.canGoBack,
                   "Open must dismiss settings and show Insights when neither client is available")
        opened.removeAll()
        var profile = Profile()
        profile.quotas = [expired, weekly]
        store.library.profiles[.codex] = profile
        let popup = menu.makeMenu()
        let visible = popup.items.filter { !$0.isHidden }
        let refresh = popup.items.first(where: { $0.keyEquivalent == "r" })
        try expect(visible.count == 3 && visible[1].isSeparatorItem &&
                   visible[2].view is NSHostingView<MenuFooter> && visible[2].keyEquivalent == "1" &&
                   visible[2].view?.frame.height == 30 &&
                   visible[0].view?.frame.width == MenuQuotaGroup.width &&
                   refresh?.allowsKeyEquivalentWhenHidden == true && refresh?.isEnabled == true &&
                   popup.items.first(where: { $0.keyEquivalent == "q" })?.allowsKeyEquivalentWhenHidden == true,
                   "one compact footer hosts the commands without shortcut slots")
        guard let controls = (visible[2].view as? NSHostingView<MenuFooter>)?.rootView else {
            throw AppCheckFailure("The menu must expose the footer controls")
        }
        controls.quit()
        try expect(quits == 1 && opened.isEmpty, "Quit must request termination without opening a window")
        popup.performActionForItem(at: 0)
        store.select(.insights)
        popup.performActionForItem(at: 2)
        try expect(opened == [.profile(.codex), .profile(.codex)] && !store.canGoBack,
                   "The provider row and Open both lead to the only available client")
        func command(_ key: String, _ code: UInt16) -> Bool {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: 0, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: code) else { return false }
            return popup.performKeyEquivalent(with: event)
        }
        store.library.profiles = [.antigravity: profile]
        store.select(.insights)
        try expect(command("1", 18) && opened == [.profile(.codex), .profile(.codex), .profile(.antigravity)] && command("r", 15) &&
                   command("q", 12) && quits == 2 && opened.count == 3,
                   "Open resolves the current home client while Refresh and Quit remain independent")
        try expect(!store.refreshingCodexQuota && !store.refreshingGeminiQuota && !store.loading,
                   "refresh must skip removed agents and agents that appeared after opening the menu")
        store.library.profiles[.codex] = profile
        let combined = menu.makeMenu()
        let entries = combined.items.filter { !$0.isHidden }
        try expect(entries.count == 5 && entries[1].isSeparatorItem && entries[3].isSeparatorItem &&
                   entries[4].view is NSHostingView<MenuFooter>, "one action per provider and one footer")
        combined.performActionForItem(at: 0)
        combined.performActionForItem(at: 2)
        try expect(Array(opened.suffix(2)) == [.profile(.codex), .profile(.antigravity)], "each provider opens its own usage page")
        store.insightTab = .weekly
        store.insightProject = .chats
        store.insightFilter = .handoffs
        store.insightDay = now
        try expect(command(",", 43) && store.productPage == .settings && store.route == .profile(.antigravity),
                   "the Settings shortcut preserves the current page")
        store.openWorkTimeline()
        try expect(store.productPage == nil && store.route == .insights && store.insightTab == .timeline &&
                   store.insightFilter == .all && store.insightProject == nil && store.insightDay == nil,
                   "Timeline opens all work even after a filtered weekly review or a settings sheet")
        store.openProductPage(.settings)
        try expect(store.productPage == .settings && store.route == .insights, "Settings uses the existing sheet")
        store.openAppTime()
        try expect(store.productPage == .settings && store.settingsTab == .sources && store.workspace.recordedApps.isEmpty,
                   "Time offers data sources without opting into recording")
        controls.openWindow()
        try expect(store.productPage == nil && store.route == .profile(.codex) && !store.canGoBack &&
                   opened.count == 7 && quits == 2,
                   "With both clients available Open presents Codex once and clears earlier navigation")
        // Seed an opt-in before creating the store so the test never starts the foreground monitor.
        var preferences = WorkspacePreferences()
        preferences.recordedApps = [.chatGPT]
        preferences.save(in: defaults)
        let tracked = AppStore(defaults: defaults, localIndex: LocalIndex(),
                               appInstallations: [.chatGPT: URL(fileURLWithPath: "/Applications/ChatGPT.app")])
        try expect(tracked.insightTabs == [.statistics, .timeline] && tracked.insightTab == .statistics,
                   "A time-only workspace opens the chart first and keeps the network timeline available")
        tracked.library.profiles[.codex] = profile
        try expect(tracked.insightTabs.map(\.rawValue) == ["Statistics", "Timeline", "Weekly review"] &&
                   tracked.insightTab == .statistics, "Statistics stays first when session history becomes available")
        tracked.openHome()
        try expect(tracked.route == .profile(.codex), "Usage becomes the starting point once Codex is available")
        tracked.openProductPage(.settings)
        tracked.openAppTime()
        try expect(tracked.productPage == nil && tracked.route == .insights &&
                   tracked.insightTab == .statistics && tracked.routeHistory == [.profile(.codex)],
                   "Time opens Statistics and preserves the original client for Back")
        tracked.openWorkTimeline()
        try expect(tracked.insightTab == .timeline && tracked.routeHistory == [.profile(.codex)],
                   "Switching tabs within Insights must not erase the return path")
        tracked.back()
        try expect(tracked.route == .profile(.codex) && !tracked.canGoBack, "Switching tabs must not add a navigation step")
        tracked.insightDay = now
        tracked.insightProject = .chats
        tracked.insightFilter = .handoffs
        tracked.insightTab = .weekly
        tracked.openAppTime()
        try expect(tracked.insightTabs == [.statistics, .timeline, .weekly] && tracked.insightTab == .statistics &&
                   tracked.route == .insights && tracked.routeHistory == [.profile(.codex)] && tracked.insightDay == now &&
                   tracked.insightProject == .chats && tracked.insightFilter == .handoffs,
                   "The Time card must preserve the work filters and open Statistics even after a weekly review")
        tracked.workspace.recordedApps = []
        tracked.applyLayout(tracked.layout(hasServers: false))
        try expect(tracked.insightTabs == [.timeline, .weekly] && tracked.insightTab == .timeline &&
                   tracked.route == .insights && tracked.routeHistory == [.profile(.codex)] && !tracked.appActivity.observing,
                   "Disabling the last time source must leave the working timeline and Back intact")
        let boundaries: [(TimeInterval, String)] = [
            (-1, ""), (0, ""), (1, "1m"), (59 * 60, "59m"), (3600, "1h"),
            (3601, "1h 1m"), (86_340, "23h 59m"), (86_400, "1d"), (2 * 86_400 + 3599, "2d 1h"),
            (6 * 86_400 + 3 * 3600 + 60, "6d 3h"), (6 * 86_400 + 3 * 3600, "6d 3h"),
            (367 * 86_400, "")
        ]
        for (seconds, expected) in boundaries {
            try expect(MenuQuotaGroup.countdown(to: now.addingTimeInterval(seconds), now: now) == expected,
                       "Unexpected compact quota countdown at \(seconds) seconds")
        }
        let width = MenuQuotaGroup.width
        // A 28 pt button can live inside a 33 pt menu bar. The whole
        // window, including its rounded corners, belongs below that bar.
        for origin: CGFloat in [0, 1440, -1920] {
            let button = NSRect(x: 610, y: origin + 954, width: 42, height: 28)
            for (hidden, safe, bar, height): (Bool, CGFloat, CGFloat, CGFloat) in [
                (false, 32, 22, 33), (true, 32, 22, 32), (true, 0, 35, 35), (true, 0, 22, 28)
            ] {
                let visible = NSRect(x: 0, y: origin, width: 1512, height: hidden ? 982 : 949)
                let bounds = UsageMenu.menuArea(visible: visible, displayTop: origin + 982,
                                                safeTop: safe, barHeight: bar)
                let point = UsageMenu.anchor(button: button, menuWidth: width, screen: bounds)
                try expect(point.y == origin + 982 - height - 2,
                           "Allow a two-point gap below the entire menu bar on each display")
            }
        }
        for x in [0.0, -1920.0, 1440.0] {
            let screen = NSRect(x: x, y: -200, width: 1440, height: 840)
            for relative in [0.0, 250.5, 1074.0, 1412.0] {
                let button = NSRect(x: x + relative, y: 640, width: 28, height: 28)
                let point = UsageMenu.anchor(button: button, menuWidth: width, screen: screen)
                try expect(point.x >= screen.minX && point.x + width <= screen.maxX && point.y < button.minY,
                           "stay on the status item's display at either edge")
                if relative > 0 && relative < 1200 {
                    try expect(point.x + width / 2 == button.midX, "centre the menu below the note, including on a second monitor")
                }
            }
        }
        for lang in AppLanguage.allCases {
            store.language = lang
            let footer = MenuFooter(store: store, refresh: MenuRefresh(agents: [.codex, .antigravity], network: nil),
                                    openWindow: {}, quit: {})
            let size = NSHostingView(rootView: footer).fittingSize
            try expect(size.height == footer.height && size.width <= MenuQuotaGroup.width &&
                       !lang.text("Open").contains("Concertino") && !lang.text("Quit").contains("Concertino"),
                       "Commands fit the menu footer in \(lang)")
            let data = MenuQuotaGroup(agent: .codex, quotas: [monthly, weekly, recent], now: now, cached: false, language: lang)
            let actual = MenuQuotaGroup(agent: .codex, quotas: mixed, now: now, cached: false, language: lang)
            try expect(actual.rows.map(\.id.minutes) == [1440, 43200] &&
                       actual.rows.map(\.fraction) == [0.75, 0] && actual.rows.map(\.period) == ["1d", "30d"] &&
                       lang.quotaWindow(43200).contains("30") && lang.quotaWindow(1440) != lang.quotaWindow(10080) &&
                       store.usageBudget(for: daily, agent: .codex, at: now).tokens == nil,
                       "Menu and profile agree on provider periods without estimating unsupported budgets")
            let short = MenuQuotaGroup(agent: .codex, quotas: [weekly, expired], now: now, cached: true, language: lang)
            let boundaries: [(Double, String)] = [
                (0, lang.percent(100)), (0.1, ">" + lang.percent(99)), (0.9, ">" + lang.percent(99)),
                (1, lang.percent(99)), (99, lang.percent(1)), (99.1, "<" + lang.percent(1)),
                (99.9, "<" + lang.percent(1)), (100, lang.percent(0))
            ]
            for (used, label) in boundaries {
                let quota = sample(10080, used, 300)
                let group = MenuQuotaGroup(agent: .codex, quotas: [quota], now: now, cached: false, language: lang)
                try expect(group.rows.first?.percentage == label && group.rows.first?.fraction == quota.remainingPercent / 100 &&
                           quota.remainingLabel(in: lang, at: now, cached: false) == lang.text("%@ left", label) &&
                           quota.remainingLabel(in: lang, at: now, cached: true) == lang.text("%@ left (last recorded)", label),
                           "Keep fractional quota distinct from empty and full without rounding the gauge in \(lang)")
            }
            let invalid = MenuQuotaGroup(agent: .codex, quotas: [sample(300, -1, 300), sample(10080, 101, 300)],
                                         now: now, cached: false, language: lang)
            try expect(invalid.rows.isEmpty && lang.quotaPercent(-1) == "–" && lang.quotaPercent(101) == "–",
                       "Invalid quota readings must not appear as empty or full")
            try expect(data.rows.map(\.id.minutes) == [300, 10080, 43200] && data.rows.map(\.fraction) == [1, 0.93, 0] &&
                       data.rows.map(\.countdown) == ["1m", "2d 12h", ""],
                       "keep a real zero, omit unknown resets, and round a final second up to a minute")
            let resets = MenuQuotaGroup(agent: .antigravity, quotas: [
                sample(300, 0, 17_940, group: "Gemini"), sample(10080, 10, 486_000, group: "Gemini")
            ], now: now, cached: true, language: lang, claudeQuotas: [
                sample(300, 0, 18_000, group: "Claude"), sample(10080, 10, 86_400, group: "Claude")
            ])
            try expect(resets.rows.map(\.countdown) == ["4h 59m", "5d 15h", "5h", "1d"] &&
                       resets.rows[0].details.contains(lang.text("Resets %@", lang.timestamp(now.addingTimeInterval(17_940)))),
                       "Compact menu countdowns and localized reset times must coexist in \(lang)")
            try expect(short.rows.map(\.id.minutes) == [10080] && short.rows[0].lastKnown && short.height < data.height &&
                       short.accessibleSummary.contains(lang.percent(93)), "skip expired windows and describe cached readings")
            let ag = MenuQuotaGroup(agent: .antigravity, quotas: [sample(10080, 80, 280_000, group: "Gemini"),
                sample(300, 20, 70, group: "Other models")], now: now, cached: false, language: lang)
            try expect(ag.rows.count == 1 && ag.models == ["Gemini"] && ag.rows[0].id.minutes == 10080 && ag.plan == nil,
                       "skip unrelated models and keep only reported periods")
            let claude = [sample(10080, 100, 200_000, group: "Claude + GPT"),
                          sample(300, 0, nil, group: "Claude + GPT")]
            let both = MenuQuotaGroup(agent: .antigravity, quotas: [sample(10080, 22, 300_000, group: "Gemini"),
                sample(300, 8, 5580, group: "Gemini")], now: now, cached: false, language: lang,
                antigravityPlan: "AI Pro", claudeQuotas: claude)
            try expect(both.rows.map(\.id.model) == ["Gemini", "Gemini", "Claude", "Claude"] &&
                       both.rows.map(\.id.minutes) == [300, 10080, 300, 10080] && Set(both.rows.map(\.id)).count == 4 &&
                       both.rows.map(\.fraction) == [0.92, 0.78, 1, 0] && both.plan == "AI Pro",
                       "each model needs its own identity and value even when periods match")
            try expect(both.models == ["Gemini", "Claude"] && both.rows.map(\.period) == ["5h", "7d", "5h", "7d"] &&
                       both.rows[2].countdown.isEmpty && !both.rows[3].countdown.isEmpty &&
                       both.accessibleSummary.contains("Claude + GPT"), "keep the shared pool name and only reported countdowns")
            let sparse = MenuQuotaGroup(agent: .antigravity, quotas: [sample(300, 0, 18_000, group: "Gemini")],
                now: now, cached: false, language: lang, claudeQuotas: [claude[0]])
            try expect(sparse.models == both.models && sparse.rows.map(\.id.minutes) == [300, 10080] &&
                       sparse.rows.map(\.id.model) == ["Gemini", "Claude"] && sparse.rows.map(\.fraction) == [1, 0] &&
                       sparse.height == both.height - 2 * MenuQuotaGroup.rowHeight,
                       "omit missing periods without shifting a reading to another model")
            let partial = MenuQuotaGroup(agent: .antigravity, quotas: [], now: now, cached: true, language: lang,
                claudeQuotas: [sample(300, 92, 0, group: "Claude"), claude[0]])
            try expect(partial.rows.count == 1 && partial.rows[0].id.minutes == 10080 && partial.rows[0].lastKnown,
                       "an expired Claude window must not hide another active period")
            let isolated = MenuQuotaGroup(agent: .codex, quotas: [weekly], now: now, cached: false, language: lang,
                                          claudeQuotas: claude)
            try expect(isolated.rows.count == 1 && isolated.rows[0].fraction == 0.93, "keep Antigravity out of Codex")
            let empty = MenuQuotaGroup(agent: .codex, quotas: [expired], now: now, cached: false, language: lang)
            try expect(empty.rows.isEmpty && empty.accessibleSummary.contains(lang.text("Usage unavailable")),
                       "absent quota is different from 0% remaining")
            var longName = weekly
            longName.planName = "Academic Researchers Plus"
            let single = MenuQuotaGroup(agent: .codex, quotas: [longName], now: now, cached: false, language: lang)
            let pair = MenuQuotaGroup(agent: .codex, quotas: [recent, weekly], now: now, cached: false, language: lang)
            try expect(single.rows.map(\.period) == ["7d"] && short.rows.map(\.period) == ["7d"] &&
                       data.rows.map(\.period) == ["5h", "7d", "30d"] &&
                       single.rows.map(\.period) == ag.rows.map(\.period) &&
                       pair.rows.map(\.period) == both.rows.prefix(2).map(\.period) &&
                       single.accessibleSummary.contains(lang.text("7d")),
                       "Keep Codex and Antigravity periods compact and their descriptions localized in \(lang)")
            try expect(single.height == empty.height && single.height + MenuQuotaGroup.rowHeight == pair.height &&
                       pair.height + MenuQuotaGroup.rowHeight == data.height,
                       "one line per active window including the monthly Codex window")
            let codexOnly = MenuQuotaCard(data: single, tint: .blue, modelColumn: false, action: {}).frame(width: MenuQuotaGroup.width)
            try expect(NSHostingView(rootView: codexOnly).fittingSize.height == single.height, "Codex-only menu clipped in \(lang)")
            for group in [empty, short, single, pair, data, ag, both, partial, sparse, actual] {
                let view = MenuQuotaCard(data: group, tint: .blue, action: {}).frame(width: MenuQuotaGroup.width)
                try expect(NSHostingView(rootView: view).fittingSize.height == group.height, "menu group clipped in \(lang)")
            }
        }
    }

    @MainActor private static func quotaRecovery() async throws {
        let suite = "io.github.idealstarry.concertino.recovery." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let now = Date(), clock = ContinuousClock.now
        var week = Quota(minutes: 10080, usedPercent: 25, resets: now.addingTimeInterval(3600),
                         observed: now, group: "Gemini", source: "Antigravity CLI")
        week.planName = "AI Pro"
        let short = Quota(minutes: 300, usedPercent: 50, resets: now.addingTimeInterval(4),
                          observed: now, group: "Gemini", source: "Antigravity CLI")
        var schedule = AppStore.QuotaRefresh()
        schedule.record([short, week], at: now, clock: clock)
        try expect(!schedule.due(maxAge: 300, at: now, clock: clock) &&
                   schedule.due(maxAge: 300, at: now.addingTimeInterval(4), clock: clock + .seconds(4)),
                   "The fresh week masked a five-hour reset")
        schedule.record([week], at: now, clock: clock)
        schedule.record(nil, at: now.addingTimeInterval(5), clock: clock + .seconds(5))
        try expect(!schedule.due(maxAge: 300, clock: clock + .seconds(6)) &&
                   schedule.due(maxAge: 300, clock: clock + .seconds(15)),
                   "An earlier success blocked a retry or a failure caused a busy loop")

        let recovered = AntigravityCLI.QuotaReport(gemini: [week], claude: [])
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home),
                             fetchAntigravityQuota: { recovered }, fetchCodexQuota: { nil })
        store.acceptAntigravityReport(recovered, manual: false)
        store.select(.profile(.antigravity))
        store.acceptAntigravityReport(nil, manual: true)
        try expect(store.usesCachedQuota(for: .antigravity) && store.menuAgents == [.antigravity] &&
                   store.readings(for: .antigravity, at: now) == [week] && !store.geminiReportIsLive &&
                   store.detectedAgents == [.antigravity] && store.combinedUsage.entries.map(\.id) == [.antigravity] &&
                   store.route == .profile(.antigravity),
                   "A failed Gemini-only refresh removed the selected page, last reading or retry")
        let reopened = AppStore(defaults: defaults, localIndex: LocalIndex(home: home),
                                fetchAntigravityQuota: { nil }, fetchCodexQuota: { nil })
        try expect(reopened.detectedAgents.isEmpty && reopened.menuAgents == [.antigravity],
                   "A disk cache alone should not register a client")
        store.refreshGeminiQuotaIfStale(maxAge: 300)
        try expect(!store.refreshingGeminiQuota, "Unprompted retry bypassed the failure cooldown")
        let refresh = MenuRefresh(agents: [.antigravity], network: nil)
        refresh.perform(in: store)
        try expect(refresh.isRefreshing(in: store) && !refresh.canRefresh(in: store),
                   "A manual retry was throttled or failed to coalesce")
        for _ in 0..<200 where store.refreshingGeminiQuota { try await Task.sleep(for: .milliseconds(5)) }
        try expect(store.geminiReportIsLive && !store.refreshingGeminiQuota && refresh.canRefresh(in: store),
                   "Manual retry did not restore the live reading")
        store.acceptAntigravityReport(nil, manual: true)
        store.refreshGeminiQuotaIfStale(maxAge: 300, retryAfterFailure: 0)
        try expect(store.refreshingGeminiQuota, "A previous success blocked the automatic retry")
        store.refreshMenuQuotas([.antigravity])
        try expect(refresh.isRefreshing(in: store), "A concurrent menu refresh did not join the automatic retry")
        for _ in 0..<200 where store.refreshingGeminiQuota { try await Task.sleep(for: .milliseconds(5)) }
        try expect(store.geminiReportIsLive && !store.refreshingGeminiQuota, "Automatic retry did not recover")
        store.refreshMenuIfNeeded()
        try expect(!store.refreshingGeminiQuota, "A fresh menu triggered duplicate provider work")
        var library = Library(), codex = Profile()
        codex.available = true
        library.profiles[.codex] = codex
        library.profiles[.antigravity] = Profile()
        store.loadTestLibrary(library)
        store.select(.profile(.antigravity))
        store.acceptAntigravityReport(nil, manual: false)
        try expect(store.route == .profile(.antigravity) && store.detectedAgents == [.codex, .antigravity] &&
                   store.usesCachedQuota(for: .antigravity), "A failed lookup switched the user back to Codex")
        store.acceptAntigravityReport(.init(gemini: [], claude: []), manual: true)
        try expect(store.detectedAgents == [.codex] && store.route == .profile(.codex),
                   "A confirmed empty report should clear the CLI-only profile")
        store.acceptAntigravityReport(recovered, manual: false)
        store.workspace.disabledAgents.insert(.antigravity)
        store.workspace.disabledAgents.remove(.antigravity)
        try expect(!store.detectedAgents.contains(.antigravity), "Re-enabling a source reused stale CLI detection")
    }

    @MainActor static func menuPlans() async throws {
        try await quotaRecovery()
        let suite = "io.github.idealstarry.concertino.plans." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home))
        let now = Date()
        let week = Quota(minutes: 10080, usedPercent: 25, resets: now.addingTimeInterval(3600),
                         observed: now, group: "Gemini", source: "Antigravity CLI")
        func menuData() -> MenuQuotaGroup {
            MenuQuotaGroup(agent: .antigravity, quotas: store.readings(for: .antigravity, at: Date()), now: Date(),
                           cached: store.usesCachedQuota(for: .antigravity), language: .english,
                           antigravityPlan: store.antigravityMenuPlan, claudeQuotas: store.claudeMenuQuotas)
        }
        func menuPlan() -> String? { menuData().plan }
        func waitForPlan(_ expected: String) async throws {
            for _ in 0..<100 where menuPlan() != expected { try await Task.sleep(for: .milliseconds(10)) }
            try expect(menuPlan() == expected, "menu did not pick up \(expected)")
        }
        let claude = Quota(minutes: 10080, usedPercent: 97, resets: now.addingTimeInterval(7200),
                           observed: now, group: "Claude + GPT", source: "Antigravity CLI")
        let report = AntigravityCLI.QuotaReport(gemini: [week], claude: [claude])
        store.acceptAntigravityReport(.init(gemini: [], claude: [claude]), manual: false) { "AI Pro" }
        try expect(store.menuAgents == [.antigravity] && store.detectedAgents.isEmpty &&
                   store.readings(for: .antigravity, at: now).isEmpty && menuData().rows.count == 1,
                   "Claude-only availability must not create a main window profile")
        var opened: [Route?] = []
        let menu = UsageMenu(store: store) { opened.append(store.route) }
        menu.makeMenu().performActionForItem(at: 0)
        store.acceptAntigravityReport(report, manual: false) { "AI Pro" }
        try await waitForPlan("AI Pro")
        menu.makeMenu().performActionForItem(at: 0)
        try expect(opened == [.insights, .profile(.antigravity)],
                   "A Claude-only row uses the fallback page until Antigravity has a profile")
        let saved = defaults.data(forKey: "antigravityGeminiCLIQuota") ?? Data()
        let restored = try JSONDecoder().decode([Quota].self, from: saved)
        try expect(restored == [week] && !String(decoding: saved, as: UTF8.self).contains("AI Pro") &&
                   store.readings(for: .antigravity, at: now) == [week] && menuData().rows.count == 2,
                   "only the menu can see Claude, the Gemini cache must be unchanged")
        store.acceptAntigravityReport(report, manual: false) { fatalError("unnecessary lookup for unchanged quota") }
        try expect(menuPlan() == "AI Pro", "unchanged live readings should keep the label")
        store.acceptAntigravityReport(report, manual: true) { "AI Ultra" }
        try await waitForPlan("AI Ultra")
        store.acceptAntigravityReport(nil, manual: false) { fatalError("failed quota lookup cannot start the CLI again") }
        try expect(menuPlan() == nil && menuData().rows.count == 2 && menuData().rows.allSatisfy(\.lastKnown) &&
                   store.readings(for: .antigravity, at: Date()) == [week],
                   "a failed refresh hides the account label but retains the last reading")
        let blocked = DispatchSemaphore(value: 0)
        defer { blocked.signal() }
        store.acceptAntigravityReport(report, manual: true) {
            _ = blocked.wait(timeout: .now() + 2)
            return "AI Pro"
        }
        var explicit = week
        explicit.planName = "AI Plus"
        store.acceptAntigravityReport(.init(gemini: [explicit], claude: []), manual: false) { fatalError("explicit tier is sufficient") }
        blocked.signal()
        try await Task.sleep(for: .milliseconds(30))
        try expect(menuPlan() == "AI Plus" && store.antigravityMenuPlan == nil && store.claudeMenuQuotas.isEmpty,
                   "a new account should replace all previous windows and ignore late results")
        store.acceptAntigravityReport(.init(gemini: [], claude: []), manual: false) { fatalError("no quota to label") }
        try expect(menuPlan() == nil, "an empty report displayed a plan")
        store.acceptAntigravityReport(report, manual: false) { "Free" }
        try await waitForPlan("Free")
        store.workspace.disabledAgents = Set(Agent.allCases)
        try expect(store.antigravityMenuPlan == nil && menuPlan() == nil && store.claudeMenuQuotas.isEmpty &&
                   store.menuAgents.isEmpty, "disabling an agent retained menu data")
    }

    @MainActor
    static func transcriptRefresh() throws {
        let answer = "| 阶段 | 文案 |\n|---|---|\n| 原句 | 图片压缩操作已完成 |\n| 初稿 | 图片压缩成功 |\n| 成稿 | **图片压缩成功** |\n\n全部完成。"
        let blocks = MessageDocuments().document(answer, assistant: false).blocks
        guard case .table(let table) = blocks.first else { throw AppCheckFailure("Missing summary table") }
        try expect(blocks.count == 2 && table.columns.count == 2 && table.rows.count == 4 &&
                   String(table.rows[3][1].characters) == "图片压缩成功", "Transcripts should render tables and emphasis")

        let id = UUID().uuidString
        var transcript = SessionTranscriptState(sessionID: id)
        let error = CocoaError(.fileReadNoPermission)
        transcript.didFail(error)
        try expect(transcript.entry == nil && transcript.readError != nil, "Initial read failure must be visible")

        transcript.didRead([Message(id: 1, isUser: false, text: "First reply")])
        try expect(transcript.readError == nil, "First successful read must clear the initial error")
        guard let firstRead = transcript.entry?.readAt else { throw AppCheckFailure("Missing initial read time") }
        var reopened = SessionTranscriptState(sessionID: id)
        reopened.didFail(error)
        try expect(reopened.readError != nil, "Failed cached refresh must be visible")
        try expect(reopened.entry?.messages.map(\.text) == ["First reply"], "Failed refresh discarded cached messages")
        try expect(reopened.entry?.readAt == firstRead, "Failed refresh advanced the last successful read time")

        reopened.didRead([Message(id: 2, isUser: false, text: "Latest reply")])
        try expect(reopened.readError == nil && reopened.entry?.messages.map(\.text) == ["Latest reply"],
                   "Retry did not recover the latest reply")
        try expect(SessionTranscriptState(sessionID: UUID().uuidString).entry == nil, "Cache crossed session identities")
    }

    @MainActor
    static func sevenDayUsage() throws {
        let end = Date(timeIntervalSince1970: 1_797_071_335)
        var sample = Profile()
        sample.available = true
        let days = TokenActivity.lastSevenDays(through: end)
        let events = [(days[0].addingTimeInterval(-1), 999), (days[0], 2_000_000),
                      (days[1].addingTimeInterval(-0.001), 3), (days[6].addingTimeInterval(-1), 4),
                      (end, 9), (end.addingTimeInterval(1), 999)]
        sample.events = events.map {
            UsageEvent(date: $0.0, tokens: $0.1, requestID: nil)
        }
        let intervals = CombinedUsage.Interval.week(sample, endingAt: end)
        try expect(intervals.map(\.day) == days && intervals.map(\.usage.count) == [2_000_003, 0, 0, 0, 0, 4, 9]
                   && WindowUsage(combining: intervals.map(\.usage)).count ==
                      sample.tokens(since: days[0], through: end, includingStart: true),
                   "Seven bars must cover today and the six previous calendar days, including the first midnight")
        let jan1 = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 1))!
        let december = TokenActivity.lastSevenDays(through: jan1)[0]
        for lang in AppLanguage.allCases {
            let label = lang.usageDates(days[0]...end)
            try expect(label == lang.usageDates(days[0]...days[6]) && !label.contains(":"),
                       "The seven-day date label moved during the day in \(lang)")
            let newYear = lang.usageDates(december...jan1)
            try expect(newYear.contains("2026") && newYear.contains("2027") && !newYear.contains(":"),
                       "Cross-year usage dates must identify both years in \(lang)")
        }
        var pacific = Calendar(identifier: .gregorian)
        pacific.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        for (month, date, hours) in [(3, 8, 23), (11, 1, 25)] {
            let midnight = pacific.date(from: DateComponents(year: 2026, month: month, day: date + 1))!
            let week = TokenActivity.lastSevenDays(through: midnight, calendar: pacific)
            let pricing = APIEstimate.period(through: midnight, calendar: pacific)
            try expect(pacific.dateComponents([.day], from: pricing.lowerBound, to: pricing.upperBound).day == 29 &&
                       pacific.startOfDay(for: pricing.lowerBound) == pricing.lowerBound,
                       "The estimate must use 30 local dates across both daylight saving changes")
            var local = Profile()
            local.available = true
            local.events = week.map { UsageEvent(date: $0, tokens: 1, requestID: nil) }
            let bars = CombinedUsage.Interval.week(local, endingAt: midnight, calendar: pacific)
            try expect(week[6].timeIntervalSince(week[5]) == Double(hours * 3600)
                       && bars.map(\.usage.count) == Array(repeating: 1, count: 7),
                       "Daylight saving time moved a midnight event to a different day")
        }
        sample.markIncompleteUsage(from: days[4], through: days[4])
        let partial = CombinedUsage.Interval.week(sample, endingAt: end)
        try expect(partial[4].usage.unavailable && !partial[3].usage.unavailable
                   && WindowUsage(combining: partial.map(\.usage)).lowerBound,
                   "An unknown interval must not be treated as a measured zero")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = CombinedUsage.cacheURL(in: directory, codexHome: directory)
        let other = CombinedUsage.cacheURL(in: directory, codexHome: directory.appendingPathComponent("other"))
        sample.sessions = 42
        sample.projectTokens = [.project("/private/sample-project"): 17]
        sample.quotas = [Quota(minutes: 300, usedPercent: 30, resets: nil, observed: end)]
        var library = Library(refreshed: end)
        library.profiles = [.codex: sample, .antigravity: Profile()]
        let summary = CombinedUsage(library)
        summary.save(at: cache)
        let restored = CombinedUsage.saved(at: cache, now: end)
        try expect(restored?.week.count == summary.week.count && restored?.partial == true &&
                   restored?.entries.first?.sessions == 42 && restored?.entries.first?.quotas == sample.quotas,
                   "Startup preview lost coverage or the original quota timestamp")
        let bytes = try Data(contentsOf: cache)
        try expect(bytes.range(of: Data("sample-project".utf8)) == nil && cache != other &&
                   CombinedUsage.saved(at: cache, now: end.addingTimeInterval(-1)) == nil &&
                   CombinedUsage.saved(at: cache, now: end.addingTimeInterval(86_400)) == nil,
                   "Startup preview crossed days or data sources, or persisted a project path")
        try Data("invalid".utf8).write(to: cache)
        try expect(CombinedUsage.saved(at: cache, now: end) == nil, "A broken preview must fall back to a scan")

        let english = AppLanguage.english
        try expect(english.linkedPairCount(1) == "1 linked pair" && english.linkedPairCount(2) == "2 linked pairs"
                   && english.connectedProjectCount(1) == "1 project connected" && english.connectedProjectCount(2) == "2 projects connected"
                   && english.sessionCount(1) == "1 session",
                   "Usage summaries should agree with their counts")
        let now = Date()
        var profile = Profile()
        let start = Calendar.current.startOfDay(for: now)
        func reading() -> WindowUsage { CombinedUsage.Interval.week(profile, endingAt: now)[6].usage }
        func emptyState(breakdown: Bool) -> String {
            ProfileView.emptyWeeklyUsageKey(profile, through: now, breakdown: breakdown)
        }
        try expect(emptyState(breakdown: false) == "Usage unavailable", "Unavailable history displayed as zero")
        try expect(reading().compact(in: .english) == "—" && reading().description(in: .english) == "Unavailable",
                   "Missing records must remain unknown in chart labels and spoken descriptions")
        profile.available = true
        try expect(reading().compact(in: .english) == "0" && reading().description(in: .english) == "0 tokens",
                   "A verified empty window should show an exact zero")
        try expect(emptyState(breakdown: true) == "No usage in the last 7 days", "Complete empty history should display zero")
        profile.events = [UsageEvent(date: now, tokens: 100, requestID: nil)]
        try expect(reading().compact(in: .english) == "100" && reading().description(in: .english) == "100 tokens",
                   "A complete usage window should show its exact total")
        try expect(profile.breakdown.total == 0 && emptyState(breakdown: true) == "Token breakdown unavailable",
                   "Total-only usage must identify missing categories")

        profile.events = [UsageEvent(date: now.addingTimeInterval(-8 * 86_400), tokens: 100, requestID: nil)]
        try expect(emptyState(breakdown: true) == "No usage in the last 7 days", "An old event leaked into the seven-day window")
        profile.markIncompleteUsage(from: now, through: now)
        try expect(emptyState(breakdown: false) == "Usage unavailable" && emptyState(breakdown: true) == "Usage unavailable",
                   "Incomplete seven-day coverage displayed as zero")
        profile.events = [UsageEvent(date: start, tokens: 100, requestID: nil)]
        try expect(reading().overviewCount(in: .english) == "100+" && reading().compact(in: .english) == "At least 100"
                   && reading().description(in: .english) == "At least 100 tokens",
                   "Partial usage including the first event at midnight must show a lower bound")

        profile.projectTokens = [.chats: 150, .unidentified: 100, .project("/fixture"): 750]
        profile.modelTokens = ["known": 100]
        try expect(profile.recordedWeekTokens == 1000, "Model shares must include tokens without a model or project")
    }

    @MainActor static func profileLayout() throws {
        for lang in AppLanguage.allCases {
            try expect(lang.usageShare(64, total: 16_206) == "<" + lang.percent(1)
                       && lang.usageShare(42, total: 16_206) != lang.percent(0)
                       && lang.usageShare(8460, total: 16_206) == lang.percent(52)
                       && lang.usageShare(0, total: 0) == "—", "Usage share lost a small positive value")
        }
        let suite = "io.github.idealstarry.concertino.check." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let store = AppStore(defaults: defaults, localIndex: LocalIndex(home: home), fetchCodexQuota: { nil })
        let now = Date()

        // Measure the real layout without presenting a window or running profile refresh tasks.
        @MainActor func measure(_ store: AppStore, width: CGFloat) -> CGFloat {
            let view = ProfileView(agent: .codex, availableWidth: width)
                .modifier(AppEnvironment(store: store))
                .frame(width: width)
            return NSHostingView(rootView: view).fittingSize.height
        }
        @MainActor func height(width: CGFloat, used: Double?, early: Bool = false, weeklyOnly: Bool = false) -> CGFloat {
            var profile = Profile()
            profile.available = true
            if let used {
                profile.quotas = (weeklyOnly ? [10_080] : [300, 10_080]).map { minutes in
                    Quota(minutes: minutes, usedPercent: used,
                          resets: now.addingTimeInterval(Double(minutes) * (early ? 59.4 : 30)), observed: now)
                }
            }
            var library = Library(refreshed: now)
            library.profiles[.codex] = profile
            store.library = library
            return measure(store, width: width)
        }

        let widths = [DesignTokens.profileTwoColumnBreakpoint, DesignTokens.profileThreeColumnBreakpoint,
                      1240, 1512, 2200]
        var baseline: [CGFloat: CGFloat] = [:]
        for width in widths {
            let heights = [nil, 0, 25, 85, 100].map { height(width: width, used: $0) }
                + [height(width: width, used: 3, early: true, weeklyOnly: true), height(width: width, used: 3, early: true)]
            try expect(heights[0] > 0 && Set(heights).count == 1,
                       "Forecast length moved the usage cards at width \(width): \(heights)")
            baseline[width] = heights[0]
        }

        // Three equal bursts consume different percentages of the same account's two windows.
        for minutes in [[10_080], [300, 10_080]] {
            let name = suite + ".\(minutes.count)"
            let isolated = UserDefaults(suiteName: name)!
            defer { isolated.removePersistentDomain(forName: name) }
            let measured = AppStore(defaults: isolated, localIndex: LocalIndex(home: home), fetchCodexQuota: { nil })
            var profile = Profile()
            profile.available = true
            for step in 0...3 {
                let observed = now.addingTimeInterval(Double(step - 3) * 60)
                if step > 0 {
                    profile.events.append(UsageEvent(date: observed.addingTimeInterval(-30), tokens: 140_000_000,
                                                     requestID: nil, model: "gpt"))
                }
                profile.quotas = minutes.map { window in
                    let used = window == 300 ? 55 + step * 10 : 76 + step * 2
                    return Quota(minutes: window, usedPercent: Double(used),
                                 resets: now.addingTimeInterval(Double(window) * 30), observed: observed)
                }
                var library = Library(refreshed: observed)
                library.profiles[.codex] = profile
                measured.library = library
            }
            try expect(measured.readings(for: .codex, at: now).map(\.minutes) == minutes,
                       "Unexpected quota windows for \(minutes)")
            for quota in profile.quotas {
                let usage = measured.usageBudget(for: quota, agent: .codex, at: now)
                try expect(usage.windowMinutes == quota.minutes &&
                           usage.displayTokens == (quota.minutes == 300 ? 210_000_000 : 1_260_000_000),
                           "Usage must keep the matching estimate for \(quota.minutes) minutes")
                guard case let .projection(forecast) = measured.forecast(quota, for: .codex, at: now),
                      forecast.depletion != nil else { throw AppCheckFailure("Expected a multi-line depletion forecast") }
            }
            for width in widths {
                let result = measure(measured, width: width)
                try expect(result == baseline[width],
                           "Token estimates moved the usage cards for \(minutes) at \(width) pt: \(result) vs \(baseline[width] ?? 0)")
            }
        }
        @MainActor func chartHeight(_ intervals: [CombinedUsage.Interval]) -> CGFloat {
            let chart = SevenDayBarChart(intervals: intervals, tint: .blue, barWidth: nil,
                                         showDayLabels: true, interactive: true)
            return NSHostingView(rootView: chart.frame(width: 300)).fittingSize.height
        }
        try expect(chartHeight([]) == chartHeight(CombinedUsage.Interval.week(nil, endingAt: now)),
                   "Missing data moved the seven-day chart footer")
        let sample = [0, 200, 5_000, 450_000, 45_000_000, 600_000_000, 2_100_000_000].map {
            CombinedUsage.Interval(day: now, usage: WindowUsage(count: $0, incomplete: false))
        }
        let typical = [181, 190, 60, 261, 100, 174, 655].map {
            CombinedUsage.Interval(day: now, usage: WindowUsage(count: $0 * 1_000_000, incomplete: false))
        }
        for lang in AppLanguage.allCases {
            let labels = SevenDayBarChart.valueLabels(sample, in: lang, width: 450, spacing: 8)
            try expect(labels == sample.map { $0.usage.overviewCount(in: lang) } &&
                       SevenDayBarChart.valueLabels(sample, in: lang, width: 160, spacing: 8) == nil,
                       "Show every daily value when it fits and keep narrow charts legible in \(lang)")
            for width in [280, 300, 312] {
                try expect(SevenDayBarChart.valueLabels(typical, in: lang, width: CGFloat(width), spacing: 8) ==
                           typical.map { $0.usage.overviewCount(in: lang) },
                           "A localized amount hid the whole week in \(lang) at \(width) pt")
            }
        }
    }

    @MainActor static func timeDurationLayout() throws {
        // The old 88 pt column clipped the last unit in “37小时54分钟”.
        let samples: [TimeInterval] = [0, 59, 3599, 37 * 3600 + 54 * 60, 719 * 3600 + 59 * 60]
        let now = Date()
        let today = AppActivityDay(seconds: 7 * 3600 + 20 * 60)
        var days = ForegroundCounter.History()
        for offset in 0..<30 {
            let day = Calendar.current.date(byAdding: .day, value: -offset, to: now)!
            days[.chatGPT, default: [:]][AppActivityDay.key(day, calendar: .current)] = today
        }
        let suite = "io.github.idealstarry.concertino.check." + UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: UserDefaults(suiteName: suite)!)
        for lang in AppLanguage.allCases {
            store.language = lang
            var widths = Set<CGFloat>()
            for seconds in samples {
                let value = lang.duration(seconds, compact: true)
                let text = Text(verbatim: value).monospacedDigit().fixedSize()
                    .environment(\.locale, lang.locale)
                let cell = AppTimeDuration(seconds: seconds)
                    .environment(\.appLanguage, lang).environment(\.locale, lang.locale)
                let width = NSHostingView(rootView: cell).fittingSize.width
                try expect(width >= NSHostingView(rootView: text).fittingSize.width,
                           "Time column truncates \(value) in \(lang)")
                widths.insert(width)
            }
            try expect(widths.count == 1, "Switching between a day and the month shifted the bars in \(lang)")
            // Exercise the two-line header breakpoint as well as the wide plot.
            for width: CGFloat in [350, 430, 476, 795] {
                let heights = AppTimeRange.allCases.map { range in
                    let period = AppActivityPeriod(range == .hours ? [:] : days, enabled: [.chatGPT], range: range, now: now)
                    let view = VStack { TimeDetails(period: period, today: today, range: .constant(range)) }
                        .frame(width: width).modifier(AppEnvironment(store: store))
                    return NSHostingView(rootView: view).fittingSize.height
                }
                try expect(Set(heights).count == 1, "Time range moved the next card at \(width) in \(lang): \(heights)")
            }
            // One more app adds an expansion control but still shows six rows.
            // Crossing that threshold used to push the whole stack down one row.
            let limit = AppActivityPeriod.visibleAppCount
            let apps = (0...limit).map { PersonalApp.mac("test.foreground.\($0)") }
            let active = AppActivityDay(seconds: 36, switches: 1)
            let day = AppActivityDay.key(now, calendar: .current)
            for size in [CGSize(width: 582, height: 880), CGSize(width: 1080, height: 1080)] {
                let layout = DetailLayout(viewport: size)
                let heights = AppTimeRange.allCases.map { range in
                    let enabled = Set(apps.prefix(range == .month ? limit + 1 : limit))
                    let key = range == .hours ? ForegroundCounter.minute(now) - 1 : day
                    let history = Dictionary(uniqueKeysWithValues: enabled.map { ($0, [key: active]) })
                    let period = AppActivityPeriod(history, enabled: enabled, range: range, now: now)
                    let view = VStack(spacing: layout.gap) {
                        TimeDetails(period: period, today: today, range: .constant(range))
                    }
                    .environment(\.detailLayout, layout)
                    .frame(width: size.width).modifier(AppEnvironment(store: store))
                    return NSHostingView(rootView: view).fittingSize.height
                }
                try expect(Set(heights).count == 1, "The all-apps control changed the card height at \(size) in \(lang)")
            }
        }
    }

    @MainActor static func projectLayout() throws {
        let glyph = NSHostingView(rootView: ProjectFolderGlyph()).fittingSize
        try expect(glyph == NSSize(width: RailGlyph.side, height: RailGlyph.side) &&
                   glyph == NSHostingView(rootView: ProjectFolderGlyph(open: true)).fittingSize,
                   "Project folder outline moved on expansion")
    }

    static func dashboardStates() throws {
        let measured = VPSRouteReading(name: "one", kind: "AnyTLS", port: 9443, downloads: [], uploads: [9], attempts: 4)
        let failed = VPSRouteReading(name: "two", kind: "VLESS", port: 443, downloads: [], uploads: [], attempts: 4)
        var run = VPSSample(id: Date(), pingLoss: 100, tcpMilliseconds: [], downloadMbps: nil, uploadMbps: nil,
                            transferIssue: nil, routes: [measured, failed])
        try expect(VPSTestSummary(run) == .byDirection(download: 0, upload: 1, total: 2),
                   "A measured upload must count even if ICMP and the other route time out")
        run.routeLookupIncomplete = true
        try expect(VPSTestSummary(run) == .partial(measured: 1) &&
                   VPSTestSummary(run)?.partialCoverage(.upload, plan: run.routePlan) == nil,
                   "An incomplete route list must not imply a known total")
        run.routeLookupIncomplete = nil
        var both = measured
        both.downloads = [11]
        run.routes = [both, failed]
        try expect(VPSTestSummary(run) == .routes(measured: 1, total: 2),
                   "Symmetric route results should keep their compact summary")
        try expect(VPSTestSummary(run)?.partialCoverage(.download, plan: run.routePlan) == "1/2",
                   "Partial route coverage must stay visible")
        run.routes = [both, both]
        try expect(VPSTestSummary(run)?.partialCoverage(.download, plan: run.routePlan) == nil &&
                   VPSTestSummary(run)?.partialCoverage(.upload, plan: run.routePlan) == nil,
                   "Complete coverage does not need a second label")
        var downloadOnly = both
        downloadOnly.uploads = []
        run.routes = [both, downloadOnly]
        try expect(VPSTestSummary(run)?.partialCoverage(.download, plan: run.routePlan) == nil
                   && VPSTestSummary(run)?.partialCoverage(.upload, plan: run.routePlan) == "1/2"
                   && run.measuredPingLoss == 100,
                   "A missing upload must not look like two fully measured routes")
        var legacy = both
        legacy.uploads = nil
        run.routes = [both, legacy]
        try expect(VPSTestSummary(run)?.partialCoverage(.upload, plan: run.routePlan) == nil &&
                   VPSTestSummary(run)?.partialCoverage(.download, plan: run.routePlan) == nil,
                   "An older log without upload data reported a full set of successful uploads")
        run.routes = [measured, downloadOnly]
        try expect(VPSTestSummary(run) == .byDirection(download: 1, upload: 1, total: 2),
                   "Opposite one-way successes must not be combined into two successful routes")
        let ssh = VPSSample(id: Date(), pingLoss: 100, tcpMilliseconds: [], downloadMbps: [22], uploadMbps: [], transferIssue: nil)
        try expect(VPSTestSummary(ssh) == .byDirection(download: 1, upload: 0, total: 1),
                   "A failed SSH upload must remain distinct from an older download-only log")
        run.routes = [failed]
        try expect(VPSTestSummary(run) == .noSpeeds, "No transfer data is distinct from missing routes")
        run.routes = nil
        try expect(VPSTestSummary(run) == .pingLoss(100), "A historical ping-only reading must retain its label")
        run.routeLookupFailed = true
        try expect(VPSTestSummary(run) == .noRoutes && VPSTestSummary(nil) == nil,
                   "Missing configuration must be distinct from an untested VPS")
    }

    static func forecasts() throws {
        try schedules()
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        func stale(_ minutes: Int, age: Double, cached: Bool = false) -> Bool {
            Quota(minutes: minutes, usedPercent: 15, resets: now.addingTimeInterval(3600), observed: now)
                .isLastKnown(at: now.addingTimeInterval(age), cached: cached)
        }
        try expect(!stale(300, age: 900) && stale(300, age: 901) && !stale(10080, age: 1800)
                   && stale(10080, age: 3601) && stale(10080, age: 0, cached: true) && stale(300, age: -1),
                   "Each quota window must independently mark stale, cached and future readings")
        func forecast(_ used: Double, remaining: Double, minutes: Int = 300, age: Double = 0,
                      cached: Bool = false) -> QuotaForecast {
            let q = Quota(minutes: minutes, usedPercent: used, resets: now.addingTimeInterval(remaining), observed: now)
            return QuotaForecast(q, at: now.addingTimeInterval(age), cached: cached)
        }
        let fast = forecast(30, remaining: 4 * 3600)
        guard case let .projection(hourly) = fast else { throw AppCheckFailure("Missing hourly projection") }
        try expect(hourly.pace == "Fast pace" && hourly.depletion == now.addingTimeInterval(8400)
                   && hourly.average == 30 && hourly.sustainable == 17.5,
                   "30% in the first hour must project two hours and 20 minutes left with a 17.5%/h budget")
        try expect(fast == forecast(30, remaining: 4 * 3600, age: 600),
                   "Time alone changed the pace of an unchanged observation")
        guard case let .projection(weekly) = forecast(20, remaining: 3 * 86400, minutes: 10080),
              case let .projection(balanced) = forecast(40, remaining: 3 * 3600) else {
            throw AppCheckFailure("Missing weekly or balanced projection")
        }
        try expect(weekly.pace == "Plenty left" && weekly.depletion == nil && weekly.remainingAtReset == 65
                   && weekly.average == 5 && abs(weekly.sustainable - 80 / 3.0) < 0.0001,
                   "Weekly budgets use days and must not project past a reset")
        try expect(balanced.pace == "On pace" && balanced.depletion == nil && balanced.remainingAtReset == 0,
                   "Depleting exactly at reset is on pace")
        try expect(forecast(30, remaining: 4 * 3600, cached: true) == .refresh
                   && forecast(30, remaining: 4 * 3600, age: 2 * 3600) == .refresh
                   && forecast(30, remaining: 0) == .refresh
                   && forecast(30, remaining: 4 * 3600, age: -1) == .refresh
                   && forecast(30, remaining: 6 * 3600) == .refresh
                   && forecast(99, remaining: 4 * 3600, age: 120) == .refresh
                   && forecast(30, remaining: 300, minutes: 120) == .refresh,
                   "Stale, cached, expired, unsupported and past predictions must never imply live usage")
        try expect(forecast(0, remaining: 3600) == .unused && forecast(100, remaining: 3599) == .exhausted
                   && QuotaForecast(Quota(minutes: 300, usedPercent: 2, resets: nil, observed: now),
                                    at: now, cached: false) == .refresh, "Quota boundaries and missing reset")
        for minutes in [300, 10080] {
            let duration = Double(minutes * 60)
            let unit = minutes == 300 ? 3600.0 : 86400
            let first = forecast(1, remaining: duration - 60, minutes: minutes)
            guard case let .budget(aim) = first, case .budget = forecast(2, remaining: duration, minutes: minutes),
                  case let .projection(early) = forecast(3, remaining: duration - 60, minutes: minutes) else {
                throw AppCheckFailure("Early usage needs a budget and an estimate as soon as there is meaningful use")
            }
            try expect(abs(aim - 99 * unit / (duration - 60)) < 1e-9 && early.provisional && early.pace == "Early estimate" &&
                       early.average < 3 * unit / 60 && early.depletion != nil &&
                       first == forecast(1, remaining: duration - 60, minutes: minutes, age: 600),
                       "One rounded reading or a repaint should not manufacture an extreme pace")
            let boundary = duration * 0.95
            guard case let .projection(before) = forecast(10, remaining: boundary + 1, minutes: minutes),
                  case let .projection(after) = forecast(10, remaining: boundary, minutes: minutes) else {
                throw AppCheckFailure("Predictions must be available on both sides of the former 5% gate")
            }
            try expect(before.provisional && !after.provisional && abs(before.average - after.average) < 0.1 &&
                       forecast(10, remaining: boundary + 1, minutes: minutes, cached: true) == .refresh,
                       "Crossing 5% should be continuous and should not revive a stale reading")

            let span = QuotaTrends.span(minutes)
            func sample(_ plan: String?, _ used: Double, _ offset: Double) -> Quota {
                var value = Quota(minutes: minutes, usedPercent: used, resets: now.addingTimeInterval(duration * 0.7),
                                  observed: now.addingTimeInterval(offset))
                value.planName = plan
                return value
            }
            for (from, to) in [("Plus", "Team"), ("Plus", nil), (nil, "Team")] {
                let previous = sample(from, 30, -span), changed = sample(to, 34, 0)
                var history = QuotaTrends()
                history.record([previous], for: .codex)
                try expect(history.baseline(for: changed, agent: .codex) == nil &&
                           QuotaForecast(changed, at: now, cached: false, baseline: previous) ==
                           QuotaForecast(changed, at: now, cached: false),
                           "A new or missing plan must not inherit the previous plan’s short-term pace")
                history.record([changed], for: .codex)
                try expect(history.baseline(for: sample(to, 38, span), agent: .codex) == changed,
                           "A plan transition starts a fresh trend even when both resets match")
            }
        }

        let reset = now.addingTimeInterval(5 * 86400)
        func reading(_ ago: Double, _ used: Double, drift: Double = 0, group: String = "", source: String = "Codex") -> Quota {
            Quota(minutes: 10080, usedPercent: used, resets: reset.addingTimeInterval(drift),
                  observed: now.addingTimeInterval(-ago), group: group, source: source)
        }
        var trends = QuotaTrends()
        let previous = reading(1800, 30, drift: 1)
        let current = reading(0, 34)
        trends.record([previous], for: .codex)
        trends.record([previous], for: .codex)
        trends.record([current], for: .codex)
        let base = trends.baseline(for: current, agent: .codex)
        let otherStart = reading(1800, 14, group: "Other")
        let otherEnd = reading(0, 20, group: "Other")
        var parallel = QuotaTrends()
        parallel.record([previous, otherStart], for: .antigravity)
        parallel.record([current], for: .antigravity)
        parallel.record([otherEnd, previous], for: .antigravity)
        try expect(parallel.baseline(for: otherEnd, agent: .antigravity) == otherStart &&
                   parallel.baseline(for: current, agent: .antigravity) == previous,
                   "A partial or out-of-order report must preserve each group's independent anchors")
        try expect(base == previous && trends.baseline(for: current, agent: .antigravity) == nil,
                   "A repeated report must not erase a useful anchor or cross agents")
        let reference = QuotaForecast(current, at: now, cached: false)
        guard case let .projection(steady) = reference,
              case let .projection(rising) = QuotaForecast(current, at: now, cached: false, baseline: base),
              case let .projection(flat) = QuotaForecast(current, at: now, cached: false, baseline: reading(1800, 34)) else {
            throw AppCheckFailure("Missing quota trend")
        }
        guard let earlier = rising.depletion, let referenceEnd = steady.depletion else {
            throw AppCheckFailure("A sustained high pace should predict depletion before reset")
        }
        try expect(rising.average > steady.average && rising.average <= 6 * steady.average &&
                   flat.average < steady.average && flat.average > 0 &&
                   rising.sustainable == steady.sustainable && earlier < referenceEnd,
                   "A recent burst should move the estimate without changing the budget or erasing long-term pace")
        let remainingAfterBurst = 66 - rising.nearTerm * (3.0 / 24)
        try expect(abs(earlier.timeIntervalSince(now) - (10800 + remainingAfterBurst / steady.average * 86400)) < 0.01,
                   "A brief spike must not be projected across the rest of the week")
        guard case let .projection(quiet) = QuotaForecast(reading(0, 29.5), at: now, cached: false,
                                                         baseline: reading(1800, 29.5)),
              let quietEnd = quiet.depletion else { throw AppCheckFailure("Missing quiet near-term estimate") }
        try expect(quiet.nearTerm < quiet.sustainable && quiet.average > quiet.sustainable &&
                   abs(quiet.average * quietEnd.timeIntervalSince(now) / 86400 - 70.5) < 1e-6,
                   "The displayed pace must support the depletion time even after a quiet interval")
        guard case let .projection(limited) = QuotaForecast(reading(0, 10), at: now, cached: false, baseline: reading(1800, 0)) else {
            throw AppCheckFailure("A short surge on a quiet account should still yield a projection")
        }
        try expect(limited.depletion == nil && abs(limited.remainingAtReset - 61.875) < 1e-8,
                   "A short surge should not turn into a whole-week warning")
        for bad in [reading(1800, 39), reading(1800, 10, drift: 60), reading(1800, 0, group: "Gemini"),
                    reading(1800, 30, source: "Another source"), reading(-1, 10),
                    reading(900, 0), reading(7200, 0)] {
            try expect(QuotaForecast(current, at: now, cached: false, baseline: bad) == reference,
                       "A reset, correction or different source contaminated the rate")
        }
        trends.record([reading(-60, 2, drift: 86400)], for: .codex)
        try expect(trends.baseline(for: reading(-60, 2, drift: 86400), agent: .codex) == nil,
                   "A new period leaked the previous period's trend")
        trends.record([], for: .codex)
        try expect(trends.baseline(for: current, agent: .codex) == nil, "An empty report must clear trend data")
    }

    static func schedules() throws {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let sunday = local.date(from: DateComponents(year: 2026, month: 12, day: 13))!
        let now = sunday.addingTimeInterval(19 * 3600 + 60)
        let reset = sunday.addingTimeInterval(7 * 86400 + 11 * 3600 + 31 * 60)
        let quota = Quota(minutes: 10_080, usedPercent: 24, resets: reset, observed: now)

        func history(hours: Range<Int>, count: Int = 28, weekdays: Bool = false) -> Profile {
            var profile = Profile()
            profile.available = true
            for offset in 1...count {
                let day = local.date(byAdding: .day, value: -offset, to: sunday)!
                if weekdays && local.isDateInWeekend(day) { continue }
                for hour in hours {
                    for slot in 0..<4 {
                        let time = day.addingTimeInterval(Double(hour * 3600 + slot * 900))
                        profile.readings.append(SessionTokenReading(sessionID: "job", date: time, tokens: 1))
                    }
                }
            }
            return profile
        }

        let work = history(hours: 10..<19)
        guard let routine = UsageSchedule(profile: work, through: now, calendar: local),
              let office = UsageSchedule(profile: history(hours: 10..<19, weekdays: true), through: now, calendar: local),
              let continuous = UsageSchedule(profile: history(hours: 0..<24), through: now, calendar: local),
              case let .projection(flat) = QuotaForecast(quota, at: now, cached: false),
              case let .projection(daily) = QuotaForecast(quota, at: now, cached: false, schedule: routine),
              case let .projection(always) = QuotaForecast(quota, at: now, cached: false, schedule: continuous),
              let early = flat.depletion, let later = daily.depletion else { throw AppCheckFailure("Missing work-hour model") }
        try expect(daily.usesSchedule && later.timeIntervalSince(early) > 86400 && later < reset &&
                   abs(always.average - flat.average) < 0.01 && quota.remainingPercent == 76,
                   "A workday must not be spread over 24 hours, or change the provider balance")
        let monday = sunday.addingTimeInterval(86400)
        let day = office.exposure(from: monday, to: monday.addingTimeInterval(86400))!
        let weekend = office.exposure(from: sunday, to: monday)!
        try expect(weekend < day / 2 && office.date(after: sunday, exposure: weekend) == monday,
                   "Learn regular days off and invert the weighted time axis")
        let burst = SessionTokenReading(sessionID: "job", date: work.readings[0].date, tokens: 90_000_000)
        var packed = work
        packed.readings += Array(repeating: burst, count: 500)
        packed.readings += [.init(sessionID: "today", date: now, tokens: 99),
                            .init(sessionID: "future", date: reset, tokens: 999)]
        let same = UsageSchedule(profile: packed, through: now, calendar: local)
        try expect(QuotaForecast(quota, at: now, cached: false, schedule: same) == .projection(daily),
                   "Retries, large tokens, partial days and future readings must not bias the pattern")
        var sparse = history(hours: 9..<18, count: 3)
        try expect(UsageSchedule(profile: sparse, through: now, calendar: local) == nil, "Three days cannot establish a schedule")
        sparse = work
        sparse.markIncompleteUsage(from: nil, through: sunday.addingTimeInterval(-2 * 86400))
        try expect(UsageSchedule(profile: sparse, through: now, calendar: local) == nil &&
                   QuotaForecast(quota, at: now, cached: true, schedule: routine) == .refresh &&
                   QuotaForecast(quota, at: now.addingTimeInterval(3601), cached: false, schedule: routine) == .refresh,
                   "Missing data and stale quotas must not yield a work-hour forecast")
        let evening = Quota(minutes: 300, usedPercent: 40, resets: now.addingTimeInterval(4 * 3600), observed: now)
        guard case let .projection(light) = QuotaForecast(evening, at: now, cached: false, schedule: routine) else {
            throw AppCheckFailure("Missing five-hour projection")
        }
        try expect(light.depletion == nil && light.remainingAtReset > 20, "Respect the end of the workday in short windows")

        var eastern = Calendar(identifier: .gregorian)
        eastern.timeZone = TimeZone(identifier: "America/New_York")!
        for (month, day, hours) in [(3, 8, 23), (11, 1, 25)] {
            let start = eastern.date(from: DateComponents(year: 2026, month: month, day: day))!
            let end = eastern.date(byAdding: .day, value: 1, to: start)!
            var uniform = Profile()
            uniform.available = true
            for slot in 1...(28 * 96) {
                uniform.readings.append(.init(sessionID: "continuous", date: start.addingTimeInterval(Double(-slot * 900)), tokens: 1))
            }
            let zone = UsageSchedule(profile: uniform, through: start, calendar: eastern)
            let elapsed = Double(hours * 3600)
            try expect(zone?.exposure(from: start, to: end) == elapsed && zone?.date(after: start, exposure: elapsed) == end,
                       "DST day boundaries must preserve elapsed work")
        }
    }

    // Compare actual 2x pixels. A valid saved value and a readable palette
    // alone did not catch the score applying a second luminance transform.
    @MainActor private static func checkRenderedAccents(_ environment: EnvironmentValues) throws {
        let scheme = environment.colorScheme
        let tint = Color(profileRGB: scheme == .light ? 0x76D6FF : 0xF272AC)
        var activity = TokenActivity(asOf: Date())
        var seen = Set<String>()
        activity.add([UsageEvent(date: activity.today, tokens: 1200, requestID: nil)], seen: &seen)
        activity.remaining(through: nil)
        for style in ActivityChartStyle.allCases {
            for mode in ActivityMode.allCases {
                let width: CGFloat = 700
                let days = activity.dates.suffix(6).filter { $0 > activity.today }.count
                let layout = ActivityGridLayout(width: width, style: style, mode: mode, futureDays: days)
                let chart = ActivityCalendar(activity: activity.recentWeeks(layout.weeks), mode: mode, select: { _ in },
                    tint: tint, environment: environment, layout: layout,
                    page: 0, lastPage: 0, voiceOverEnabled: false, navigate: { _ in })
                let sample = VStack(spacing: 0) {
                    tint.frame(height: 4)
                    chart
                }.frame(width: width).environment(\.colorScheme, scheme).environment(\.displayScale, 2)
                let renderer = ImageRenderer(content: sample)
                renderer.scale = 2
                guard let image = renderer.cgImage else { throw AppCheckFailure("Missing chart image") }
                let pixels = NSBitmapImageRep(cgImage: image)
                func read(_ x: Int, _ y: Int) throws -> NSColor {
                    guard let pixel = pixels.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                        throw AppCheckFailure("Missing chart pixel")
                    }
                    return pixel
                }
                let reference = try read(10, 2)
                var matched = 0
                var minimumBlue: CGFloat = 1
                // Only today's column is populated. Ignore the antialiased edges of the glyph.
                for x in (image.width - 40)..<image.width {
                    for y in 78..<(image.height - 30) {
                        let p = try read(x, y)
                        if scheme == .light, style == .score, p.blueComponent - p.redComponent > 0.07 {
                            // Composite over white. This swatch has full blue, so only the
                            // 11% staff line may lower blue along an antialiased edge.
                            minimumBlue = min(minimumBlue, 1 - (1 - p.blueComponent) * p.alphaComponent)
                        }
                        if p.alphaComponent > 0.98 && abs(p.redComponent - reference.redComponent) < 0.01 &&
                            abs(p.greenComponent - reference.greenComponent) < 0.01 &&
                            abs(p.blueComponent - reference.blueComponent) < 0.01 { matched += 1 }
                    }
                }
                try expect(matched >= 6, "Missing swatch fill in \(style) \(mode) \(scheme) (\(matched) pixels)")
                try expect(minimumBlue > 0.86, "A second stroke left a dark rim on a sky-blue note")
                var ink = 0
                for x in 0..<36 {
                    for y in 8..<69 {
                        let p = try read(x, y)
                        guard p.alphaComponent > 0.5 else { continue }
                        try expect(abs(p.redComponent - reference.redComponent) < 0.02 &&
                                   abs(p.greenComponent - reference.greenComponent) < 0.02 &&
                                   abs(p.blueComponent - reference.blueComponent) < 0.02,
                                   "The calendar heading notes must use the same client color as the chart")
                        ink += 1
                    }
                }
                try expect(ink > 12, "The activity icon must remain visible")
            }
        }
    }

    @MainActor static func activityColors() throws {
        try expect(ScoreMark.shared.trebleClef?.boundingBoxOfPath.isEmpty == false,
                   "The packaged Bravura font must supply the staff selector's treble clef")
        for size in [ControlSize.mini, .small, .regular] {
            let target = size == .mini ? NSSize(width: 28, height: 28) : NSSize(width: 40, height: 26)
            for on in [false, true] {
                let toggle = Toggle("", isOn: .constant(on)).toggleStyle(AppSwitchStyle()).controlSize(size)
                try expect(NSHostingView(rootView: toggle).fittingSize == target,
                           "The round thumb must preserve the switch hit area in both states")
            }
        }
        try expect(SettingsTab.allCases == [.general, .appearance, .sources, .network],
                   "Settings keeps General, Appearance, Data Sources and Network in order")
        let navigation = SettingsTab.allCases.map(\.symbol)
        let symbols = navigation + ["pencil", "paintbrush.pointed.fill", "circle.lefthalf.filled", "paintpalette"]
        try expect(Set(navigation).count == navigation.count &&
                   symbols.allSatisfy { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil },
                   "Settings need distinct, available native symbols")
        let paths = ScoreTheme.allCases.map { $0.pickerPath }
        for (i, path) in paths.enumerated() {
            let box = path.boundingRect
            try expect(!path.isEmpty && abs(box.midX - 16) <= 1 && abs(box.midY - 16) <= 1 &&
                       max(box.width, box.height) <= 30 && min(box.width, box.height) >= 16 &&
                       !paths.prefix(i).contains(path),
                       "Each icon theme needs a distinct, centered vector with room for the stroke")
        }
        for language in AppLanguage.allCases {
            let appearance = SettingsModePicker(selection: .constant(AppAppearance.system),
                modes: AppAppearance.allCases, label: language.text("Color mode"),
                symbol: { .system($0.symbol) }, title: { language.text($0.rawValue) })
            let expectedSize = NSHostingView(rootView: appearance).fittingSize
            let theme = SettingsModePicker(selection: .constant(ScoreTheme.music), modes: ScoreTheme.allCases,
                label: language.text("Group theme"), symbol: SettingsPickerIcon.theme, title: { $0.title(language) })
            let avatars = SettingsModePicker(selection: .constant(true), modes: [false, true],
                label: language.text("Group avatars"), symbol: SettingsPickerIcon.avatarStyle,
                title: { language.text($0 ? "Multicolor" : "Line art") })
            let clients = SettingsModePicker(selection: .constant(false), modes: [false, true],
                label: language.text("Agent logo"), symbol: SettingsPickerIcon.logoStyle,
                title: { language.text($0 ? "Multicolor" : "Monochrome") })
            try expect(NSHostingView(rootView: theme).fittingSize == expectedSize &&
                       NSHostingView(rootView: avatars).fittingSize == expectedSize &&
                       NSHostingView(rootView: clients).fittingSize == expectedSize,
                       "Group theme, avatar colors and agent logos must align with Appearance in every language")
            for style in ActivityChartStyle.allCases {
                let chart = SettingsModePicker(selection: .constant(style), modes: ActivityChartStyle.allCases,
                    label: language.text("Token activity calendar"), symbol: { .activity($0) },
                    title: { language.text($0.rawValue) })
                try expect(NSHostingView(rootView: chart).fittingSize == expectedSize &&
                           expectedSize.width == SettingsMenuLabel.columnWidth &&
                           expectedSize.height == SettingsMetrics.controlHeight,
                           "Chart and appearance controls must stay aligned in every language")
            }
            for mode in ActivityMode.allCases {
                func label(_ active: Bool) -> NSSize {
                    let button = ChartModeButton(title: language.text(mode.title), selected: active, action: {})
                    return NSHostingView(rootView: button.fixedSize()).fittingSize
                }
                try expect(label(true) == label(false), "Switching chart modes must not nudge neighboring labels")
            }
        }
        var environment = EnvironmentValues()
        for scheme in [ColorScheme.light, .dark] {
            environment.colorScheme = scheme
            for rgb in ProfileAccent.Preset.allCases.compactMap(\.rgb) + [0xFFFFFF, 0x76D6FF, 0x0B1022, 0xFCFAEB] {
                let swatch = Color(profileRGB: rgb)
                let mark = swatch.chartTint(in: environment)
                if [0x76D6FF, 0xA25BFF, 0x03BB9F].contains(rgb) {
                    try expect(mark == swatch, "Keep visible client colors intact in both appearances")
                }
                let palette = ActivityNotePalette(tint: mark, environment: environment)
                let tones = [0.0, 0.5, 1.0].map { palette.color(intensity: $0) }
                let lightness = tones.map { $0.resolve(in: environment).chartLuminance }
                let hover = palette.selected.resolve(in: environment).chartLuminance
                let peak = lightness[2]
                try expect(tones[2] == mark && lightness[0] != lightness[1] && lightness[1] != peak,
                           "Daily intensity must reach the same swatch as weekly, cumulative and heatmap marks")
                try expect((peak == 0 ? hover == 0 : hover < peak) && hover >= 0.60 * peak,
                           "Hover may gently darken the mark, never crush a bright swatch into a dark one")
                try expect(scheme == .dark ? hover > 0.09 : peak < 0.8 && lightness[0] < 0.86,
                           "Keep the lighter end of the scale distinct from the background")
            }
            try checkRenderedAccents(environment)
            let neutral = Color(profileRGB: scheme == .dark ? 0x010000 : 0xFFFFFE)
                .chartTint(in: environment).resolve(in: environment)
            try expect(abs(neutral.red - neutral.blue) < 0.012, "Contrast adjustment must keep near-grays neutral")
        }
        environment.colorScheme = .dark
        try expect(Color.black.chartTint(in: environment).resolve(in: environment).chartLuminance >= 0.299 &&
                   Color.white.chartTint(in: environment) == Color.white, "Lift dark marks without changing bright colors")
        environment.colorScheme = .light
        try expect(Color.black.chartTint(in: environment) == Color.black, "Keep the original swatch in light mode")
        try expect(ProfileAccent.Target.allCases == [.combinedActivity, .agent(.codex), .agent(.antigravity)],
                   "Settings should show combined activity first, followed by the agents in sidebar order")
        let suite = "io.github.idealstarry.concertino.tests.colors." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var codex = ProfileAccent(), antigravity = ProfileAccent()
        codex.select(.purple)
        antigravity.setCustom(0xE77531)
        codex.save(for: .codex, in: defaults)
        antigravity.save(for: .antigravity, in: defaults)
        let store = AppStore(defaults: defaults)
        try expect(store.combinedActivityColor == Color(profileRGB: 0x6266CE) &&
                   store.profileAccent(for: .combinedActivity).preset == .indigo,
                   "Preserve the saved indigo swatch across the combined grid and settings")
        var combined = store.profileAccent(for: .combinedActivity)
        combined.setCustom(0x018673)
        store.setProfileAccent(combined, for: .combinedActivity)
        try expect(store.combinedActivityColor == Color(profileRGB: 0x018673),
                   "The combined grid must immediately reflect a custom color")
        try expect(store.profileColor(for: .codex) == Color(profileRGB: codex.rgb) &&
                   store.profileColor(for: .antigravity) == Color(profileRGB: antigravity.rgb),
                   "Reply labels must keep their own agent color after editing combined activity")
        for scheme in [ColorScheme.dark, .light] {
            environment.colorScheme = scheme
            for rgb in [0x000000, 0xFFFFFF, 0x018673, 0x6266CE, 0xFCE729, 0x77D7FF, 0x1379E8, codex.rgb, antigravity.rgb] {
                let tint = Color(profileRGB: rgb)
                let label = EffortTint(color: tint).resolve(in: environment)
                let level = label.resolve(in: environment).chartLuminance
                try expect(scheme == .dark ? level >= 0.239 : level <= 0.241,
                           "A custom accent must remain legible as an effort label")
                let original = tint.resolve(in: environment).chartLuminance
                let background = MessageBubbleTint(color: tint).resolve(in: environment)
                if original > 0.012 && original < 0.93 {
                    try expect(background == tint.opacity(scheme == .light ? 0.095 : 0.16),
                               "Bubbles use the saved hue at low opacity, independently of effort label contrast")
                }
                try expect(background.resolve(in: environment).opacity > 0 && background.resolve(in: environment).opacity <= 0.17,
                           "Even black and white custom accents need subtle, visible outgoing bubbles")
                if scheme == .light ? original <= 0.24 : original >= 0.24 {
                    try expect(label == tint, "An already legible effort must retain the original color")
                }
            }
        }
        combined.select(.pink)
        store.setProfileAccent(combined, for: .combinedActivity)
        let reopened = AppStore(defaults: defaults)
        try expect(reopened.profileAccent(for: .agent(.codex)) == codex &&
                   reopened.profileAccent(for: .agent(.antigravity)) == antigravity &&
                   reopened.profileAccent(for: .combinedActivity) == combined,
                   "Reopening must keep all three color preferences independent")
        var restored = reopened.profileAccent(for: .combinedActivity)
        restored.select(.custom)
        try expect(restored.rgb == 0x018673, "The combined grid remembers its previous custom choice")
        for (left, right) in [(0xA25BFF, 0x76D6FF), (0x76D6FF, 0x03BB9F), (0x000000, 0xFFFFFF)] {
            codex.setCustom(left)
            antigravity.setCustom(right)
            reopened.setProfileAccent(codex, for: .agent(.codex))
            reopened.setProfileAccent(antigravity, for: .agent(.antigravity))
            for (agent, expected) in [(Agent.codex, left), (.antigravity, right)] {
                let target = ProfileAccent.Target.agent(agent)
                try expect(ProfileAccent.load(for: target, from: defaults).rgb == expected,
                           "Each agent saves its own accent independently of combined activity")
                for scheme in [ColorScheme.light, .dark] {
                    environment.colorScheme = scheme
                    let mark = reopened.profileMark(for: target, in: scheme).resolve(in: environment)
                    try expect(mark.profileRGB == ProfileAccent.markRGB(expected, dark: scheme == .dark),
                               "Native marks follow each edit and theme change")
                }
            }
        }
        defaults.set(Data("invalid".utf8), forKey: "profileAccent.combinedActivity")
        try expect(ProfileAccent.load(for: .combinedActivity, from: defaults).preset == .indigo,
                   "Invalid combined color data must fall back to indigo")
    }

    @MainActor static func combinedUsage() throws {
        let now = Date()
        var library = Library(refreshed: now)
        var a = Profile(), b = Profile()
        try expect(CombinedUsage(library).dollars == nil, "Missing indexes must not imply $0")
        a.available = true
        b.available = true
        library.profiles = [.codex: a, .antigravity: b]
        try expect(CombinedUsage(library).dollars == 0, "A verified empty month has no cost")
        let start = Calendar.current.date(byAdding: .day, value: -29, to: Calendar.current.startOfDay(for: now))!
        var older = a
        older.markIncompleteUsage(from: start, through: start)
        library.profiles[.codex] = older
        let month = CombinedUsage(library)
        try expect(month.pricePeriod == start...now && month.partial && month.dollars == nil &&
                   !month.week.lowerBound && month.week.count == 0,
                   "A gap before the seven-day chart makes the price unknown without changing chart coverage")
        library.profiles[.codex] = a
        let event = UsageEvent(date: now, tokens: 80_000, requestID: "a", inputTokens: 40_000,
                               cachedTokens: 30_000, outputTokens: 10_000, model: "gpt-6.2-sol")
        let unknown = UsageEvent(date: now, tokens: 100, requestID: "b")
        b.events = [unknown]
        b.apiEstimate.add(unknown)
        library.profiles[.antigravity] = b
        try expect(CombinedUsage(library).dollars == nil, "Unknown cost mixed with an empty agent must not become $0")
        a.events = [event]
        a.apiEstimate.add(event)
        library.profiles[.codex] = a
        let mixed = CombinedUsage(library)
        try expect(mixed.today.count == 80_100 && mixed.week.count == 80_100 && mixed.partial
                   && mixed.entries.first(where: { $0.id == .antigravity })?.estimate?.unpricedTokens == 100
                   && abs((mixed.dollars ?? 0) - 0.183) < 0.000_001,
                   "Totals must include both agents while pricing includes only covered events")
        guard let unknownEntry = mixed.entries.first(where: { $0.id == .antigravity }) else {
            throw AppCheckFailure("Missing agent estimate")
        }
        let detail = APIEstimateDetails(usage: mixed, entry: unknownEntry)
        let total = APIEstimateDetails(usage: mixed)
        try expect(detail.dollars == nil && detail.entries.map(\.id) == [.antigravity] &&
                   total.entries.count == 2 && total.dollars == mixed.dollars && detail.pricePeriod == total.pricePeriod,
                   "An unpriced agent must not inherit a different agent’s estimate")
        library.profiles.removeValue(forKey: .antigravity)
        let missing = CombinedUsage(library)
        try expect(missing.partial && missing.week.lowerBound && missing.today.lowerBound,
                   "An absent agent must mark aggregate readings as lower bounds")
        try expect(CombinedUsage.usd(12345.67) == "$12,345.67" && CombinedUsage.usd(0) == "$0.00",
                   "API equivalents should display plain USD amounts with two decimal places")
        try expect(CombinedUsage.usd(0.00005) == "<$0.01" && CombinedUsage.usd(nil) == "—",
                   "Missing and tiny charges need distinct display values")
    }
}

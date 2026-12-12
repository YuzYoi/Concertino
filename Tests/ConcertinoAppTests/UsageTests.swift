import AppKit
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif
@testable import ConcertinoCore

enum UsageChecks {
    @MainActor static func menuReopen() throws {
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
    }

    @MainActor
    static func transcriptRefresh() throws {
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
        let english = AppLanguage.english
        try expect(english.linkedPairCount(1) == "1 linked pair" && english.linkedPairCount(2) == "2 linked pairs"
                   && english.sessionCount(1) == "1 session" && english.currentProjectCount(1) == "1 current project",
                   "Overview and usage summaries should agree with their counts")
        let now = Date()
        var profile = Profile()
        let start = Calendar.current.startOfDay(for: now)
        func reading() -> WindowUsage { WindowUsage(profile, since: start, through: now, includingStart: true) }
        func emptyState(breakdown: Bool) -> String {
            ProfileView.emptyWeeklyUsageKey(profile, through: now, breakdown: breakdown)
        }
        try expect(emptyState(breakdown: false) == "Usage unavailable", "Unavailable history displayed as zero")
        try expect(reading().compact(in: .english) == "—" && reading().description(in: .english) == "Unavailable",
                   "Missing records must have an unknown value in the overview and profile")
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
        try expect(reading().compact(in: .english) == "At least 100"
                   && reading().description(in: .english) == "At least 100 tokens",
                   "Partial usage including the first event at midnight must show a lower bound")

        let quota = Quota(minutes: 300, usedPercent: 30, resets: now.addingTimeInterval(4 * 3600), observed: now)
        let later = now.addingTimeInterval(2 * 3600)
        try expect(quota.pace(at: now, cached: false) == "Fast pace" &&
                   quota.pace(at: later, cached: false) == "Fast pace",
                   "Time alone changed the pace of an unchanged quota observation")
        try expect(quota.pace(at: later, cached: true) == nil &&
                   quota.pace(at: now.addingTimeInterval(5 * 3600), cached: false) == nil,
                   "A cached or expired quota must not imply a live pace")
        let weekly = Quota(minutes: 10080, usedPercent: 20, resets: now.addingTimeInterval(3 * 86400), observed: now)
        try expect(weekly.pace(at: now, cached: false) == "Plenty left" && quota.pace(at: now, cached: false) == "Fast pace",
                   "Each ring should describe the pace of its own window")
        profile.projectTokens = [.chats: 150, .unidentified: 100, .project("/fixture"): 750]
        profile.modelTokens = ["known": 100]
        try expect(profile.recordedWeekTokens == 1000, "Model shares must include tokens without a model or project")
    }
}

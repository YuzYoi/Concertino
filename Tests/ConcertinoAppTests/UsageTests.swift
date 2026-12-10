import Foundation
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif
@testable import ConcertinoCore

enum UsageChecks {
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
    }
}

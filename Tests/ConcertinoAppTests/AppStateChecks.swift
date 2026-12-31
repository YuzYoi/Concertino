import Foundation

struct AppCheckFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func expect(_ condition: Bool, _ message: String) throws {
    if !condition { throw AppCheckFailure(message) }
}

#if CONCERTINO_PORTABLE_TEST
import AppKit

@main enum AppStateChecks {
    @MainActor static func main() async {
        do {
            if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--check-local-peer" {
                let bytes = try LocalTransport.call(LocalCommand(["action": "status"]),
                                                    origin: "cli", directory: CommandLine.arguments[2])
                try FileHandle.standardOutput.write(contentsOf: bytes)
                return
            }
            // This runner must never take focus from the user's input method.
            let app = NSApplication.shared
            if app.activationPolicy() != .prohibited { app.setActivationPolicy(.prohibited) }
            try expect(app.activationPolicy() == .prohibited && !app.isActive, "Offscreen checks need a background-only app")
            try GroupDirectionChecks.run()
            try await GroupPlanningChecks.run()
            try await ProjectConversationChecks.run()
            try await GroupTurnChecks.run()
            try await GroupQueueChecks.run()
            try await GroupHostChecks.run()
            try QuotaWorkloadChecks.run()
            print("Passed: quota window calibration and workload estimates")
            try await GroupQuotaChecks.run()
            try await GroupChecks.run()
            try await RemoteIdentityChecks.run()
            try await RemoteGroupChecks.run()
            try await RemoteSessionChecks.run()
            try await RemoteReceiptChecks.run()
            try await RemoteControlChecks.run()
            try await PhoneWorkspaceChecks.run()
            try await CompanionChecks.run()
            print("Passed: group routing, confirmed original replies, local history and private transfers")
            try await LocalControlChecks.run()
            print("Passed: CLI, socket isolation, approval, cancellation, stale state and single-use changes")
            try await checkUpdates()
            try await checkAPIPrices()
            print("Passed: public release versions, same-tag builds, anonymous requests and invalid responses")
            try await WorkspaceChecks.run()
            print("Passed: adaptive layout, source isolation, VPN and opt-in foreground time, switches and active days")
            try await NetworkProxyChecks.run()
            print("Passed: private profiles, refresh, proxy restore, relay isolation and inline menu controls")
            try UsageChecks.menuReopen()
            try await UsageChecks.menuPlans()
            print("Passed: menu positioning, commands, active plan and changes of account")
            try UsageChecks.transcriptRefresh()
            print("Passed: transcript refresh failure and recovery")
            try SessionNavigationChecks.run()
            print("Passed: split and compact navigation, transcript bookmarks, handoff readiness and retry diagnostics")
            try await GitWorkingChangesChecks.run()
            try await ConversationReferencesTests.run()
            try ConversationInspectorChecks.run()
            try await ReaderScreenshotChecks.run()
            try await CompactScrollerChecks.run()
            try await ConversationReadingChecks.run()
            print("Passed: Markdown, equations, local figures, reading position, subagents and conversation deliveries")
            try ReviewElicitationChecks.run()
            print("Passed: project opt-in, review form support, cancellation, timeout and exact approval")
            try UsageChecks.sevenDayUsage()
            print("Passed: seven-day usage coverage and missing breakdown")
            try UsageChecks.profileLayout()
            print("Passed: stable usage layout across quota forecasts and history loading")
            try UsageChecks.timeDurationLayout()
            print("Passed: complete localized durations and aligned time shares")
            try UsageChecks.forecasts()
            try UsageChecks.combinedUsage()
            print("Passed: hourly and weekly forecasts, combined usage and partial API estimates")
            try ActivitySeriesChecks.run()
            print("Passed: daily, weekly and running totals, coverage, month labels and pointer positions")
            try UsageChecks.activityColors()
            print("Passed: independent profile and combined activity colors across reopen")
            try UsageChecks.dashboardStates()
            print("Passed: independent VPS transfer evidence")
            try UsageChecks.projectLayout()
            print("Passed: adaptive project grid, consistent folder and review controls")
            try VPSPreferencesChecks.recoverDamagedRecords()
            print("Passed: damaged VPS preferences, legacy history and lossless backup")
            try await VPSPreferencesChecks.scopedHistory()
            print("Passed: single and all VPS tests, recovery and comparable five-run history")
            try VPSTrafficChecks.outletOrder()
            print("Passed: stable VPS branch ordering with fresh traffic")
            try VPSTrafficChecks.proxyTrafficHistory()
            print("Passed: five-minute traffic, seven-day totals, storage, idle, resets and missing samples")
            try await VPSTrafficChecks.missedSamples()
            print("Passed: missing or stalled VPS samples stop motion and reset both baselines")
            try await VPSTrafficChecks.changedAlias()
            print("Passed: SSH alias changes invalidate previously matched VPS application routes")
            try InsightChecks.run()
            try await ProjectToolsChecks.run()
            print("Passed: message provenance, local Git evidence and project review history")
            print("Passed: session timeline, path grouping, DST, source isolation, partial weeks and drill-down")
            try await RouteChecks.run()
            print("Passed: read-only comparisons, opt-in switching, verification, rollback and VPS result layout")
            try await IPMeasurementChecks.timing()
            print("Passed: first response, jitter, classified failures and cancelled load tests")
            try await IPMeasurementChecks.exitFreshness()
            print("Passed: exit verification, website probes and recovery")
            try await LibraryWindowChecks.run()
            print("Passed: menu handoff, inactive close, quick reopen, minimized and hidden windows, quit")
        } catch {
            FileHandle.standardError.write(Data("App state check failed: \(error)\n".utf8))
            exit(1)
        }
    }
}
#else
import XCTest

final class AppStateTests: XCTestCase {
    @MainActor func testInsights() throws { try InsightChecks.run() }
    @MainActor func testLocalControl() async throws { try await LocalControlChecks.run() }
    @MainActor func testRouteAdvisor() async throws { try await RouteChecks.run() }
    @MainActor func testSiteTiming() async throws { try await IPMeasurementChecks.timing() }
    @MainActor func testUpdates() async throws { try await checkUpdates() }
    @MainActor func testAPIPrices() async throws { try await checkAPIPrices() }
    @MainActor func testWorkspace() async throws { try await WorkspaceChecks.run() }
    @MainActor func testNetworkProxy() async throws { try await NetworkProxyChecks.run() }
    @MainActor func testMenuReopen() throws { try UsageChecks.menuReopen() }
    @MainActor func testLibraryWindow() async throws { try await LibraryWindowChecks.run() }
    @MainActor func testMenuPlans() async throws { try await UsageChecks.menuPlans() }
    @MainActor func testTranscriptRefresh() throws { try UsageChecks.transcriptRefresh() }
    @MainActor func testQuotaCalibration() throws { try QuotaWorkloadChecks.run() }
    @MainActor func testSessionNavigation() throws { try SessionNavigationChecks.run() }
    @MainActor func testConversationReferences() async throws { try await ConversationReferencesTests.run() }
    @MainActor func testConversationInspector() throws { try ConversationInspectorChecks.run() }
    @MainActor func testReaderScreenshots() async throws { try await ReaderScreenshotChecks.run() }
    @MainActor func testCompactScrollers() async throws { try await CompactScrollerChecks.run() }
    @MainActor func testConversationReading() async throws { try await ConversationReadingChecks.run() }
    func testReviewElicitation() throws { try ReviewElicitationChecks.run() }
    @MainActor func testSevenDayUsage() throws { try UsageChecks.sevenDayUsage() }
    @MainActor func testProfileLayout() throws { try UsageChecks.profileLayout() }
    @MainActor func testTimeDurationLayout() throws { try UsageChecks.timeDurationLayout() }
    @MainActor func testProjectLayout() throws { try UsageChecks.projectLayout() }
    func testForecasts() throws { try UsageChecks.forecasts() }
    @MainActor func testCombinedUsage() throws { try UsageChecks.combinedUsage() }
    func testActivitySeries() throws { try ActivitySeriesChecks.run() }
    @MainActor func testActivityColors() throws { try UsageChecks.activityColors() }
    func testDashboardStates() throws { try UsageChecks.dashboardStates() }
    @MainActor func testVPSPreferencesRecovery() throws { try VPSPreferencesChecks.recoverDamagedRecords() }
    @MainActor func testScopedVPSHistory() async throws { try await VPSPreferencesChecks.scopedHistory() }
    func testOutletOrder() throws { try VPSTrafficChecks.outletOrder() }
    @MainActor func testProxyTrafficHistory() throws { try VPSTrafficChecks.proxyTrafficHistory() }
    @MainActor func testMissingTrafficSamples() async throws { try await VPSTrafficChecks.missedSamples() }
    @MainActor func testChangedAlias() async throws { try await VPSTrafficChecks.changedAlias() }
    @MainActor func testIPExitFreshness() async throws { try await IPMeasurementChecks.exitFreshness() }
}
#endif

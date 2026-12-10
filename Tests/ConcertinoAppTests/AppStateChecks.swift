import Foundation

struct AppCheckFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func expect(_ condition: Bool, _ message: String) throws {
    if !condition { throw AppCheckFailure(message) }
}

#if CONCERTINO_PORTABLE_TEST
@main enum AppStateChecks {
    @MainActor static func main() async {
        do {
            try UsageChecks.transcriptRefresh()
            print("Passed: transcript refresh failure and recovery")
            try UsageChecks.sevenDayUsage()
            print("Passed: seven-day usage coverage and missing breakdown")
            try VPSPreferencesChecks.recoverDamagedRecords()
            print("Passed: damaged VPS preferences, legacy history and lossless backup")
            try VPSTrafficChecks.missedSamples()
            print("Passed: missing VPS samples stop motion and recovery resets both baselines")
            try await IPMeasurementChecks.exitFreshness()
            print("Passed: exit verification, website probes and recovery")
        } catch {
            FileHandle.standardError.write(Data("App state check failed: \(error)\n".utf8))
            exit(1)
        }
    }
}
#else
import XCTest

final class AppStateTests: XCTestCase {
    @MainActor func testTranscriptRefresh() throws { try UsageChecks.transcriptRefresh() }
    @MainActor func testSevenDayUsage() throws { try UsageChecks.sevenDayUsage() }
    @MainActor func testVPSPreferencesRecovery() throws { try VPSPreferencesChecks.recoverDamagedRecords() }
    @MainActor func testMissingTrafficSamples() throws { try VPSTrafficChecks.missedSamples() }
    @MainActor func testIPExitFreshness() async throws { try await IPMeasurementChecks.exitFreshness() }
}
#endif

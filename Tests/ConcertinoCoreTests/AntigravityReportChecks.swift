import Foundation
import SQLite3
#if !CONCERTINO_PORTABLE_TEST
import XCTest
@testable import ConcertinoCore
#endif

/// Provider-shaped fixtures only. Never invoke the installed CLI or open a user database.
enum AntigravityReportChecks {
    private struct Failure: Error { let reason: String }

    static func run() throws {
        try commandSelection()
        try reportPriority()
        try malformedReport()
        try tokenCounters()
    }

    static let commands = "Available subcommands:\n  models          List available models\n  usage           Show account quota usage"
    static let usageHelp = """
    Usage: agy usage [flags]
    Show account quota usage
      --json           Shorthand for --output-format json
      --output-format  Output format (text, json, stream-json)
    """

    static func commandSelection() throws {
        let base = ["NO_PROXY": "localhost"]
        let routed = AntigravityCLI.routing(base, localProxyPort: 18443)
        guard routed["HTTP_PROXY"] == "http://127.0.0.1:18443", routed["HTTPS_PROXY"] == routed["HTTP_PROXY"],
              routed["NO_PROXY"] == "localhost",
              AntigravityCLI.routing(base, localProxyPort: nil) == base,
              AntigravityCLI.routing(base, localProxyPort: 0) == base,
              AntigravityCLI.routing(base, localProxyPort: 65536) == base,
              AntigravityCLI.routing(routed, localProxyPort: 18555) == routed else {
            throw Failure(reason: "Quota lookup overrode explicit routes, exclusions or the active local listener")
        }
        for main in ["", "Usage: agy [prompt]", "Examples:\n  usage           Show account quota usage",
                     "Available subcommands:\n  models   List models\nFlags:\n  usage   Show account quota usage"] {
            var calls = [[String]]()
            let supported = AntigravityCLI.supportsUsageJSON { args in
                calls.append(args)
                return main
            }
            guard !supported, calls == [["--help"]] else { throw Failure(reason: "No positional prompt on older clients") }
        }
        for detail in [usageHelp, "", usageHelp.replacingOccurrences(of: "text, json,", with: "text,"),
                       usageHelp.replacingOccurrences(of: "agy usage", with: "agy models")] {
            var calls = [[String]]()
            let supported = AntigravityCLI.supportsUsageJSON { args in
                calls.append(args)
                return args == ["--help"] ? commands : detail
            }
            guard supported == (detail == usageHelp), calls == [["--help"], ["usage", "--help"]] else {
                throw Failure(reason: "Require an explicit JSON output flag on this subcommand")
            }
        }
    }

    static func reportPriority() throws {
        let observed = Date(timeIntervalSince1970: 1_750_000_000)
        let response = #"Gemini\tWeekly Limit Remaining\t87%\nClaude\tWeekly Limit Remaining\t3%"#
        func read(_ fields: String) -> AntigravityCLI.QuotaReport? {
            let json = #"{"command":{"data":{\#(fields)}},"response":"\#(response)"}"#
            return AntigravityCLI.readings(from: json, observed: observed)
        }
        let plan = #""plan_name":"Google AI Plus","plan_tier":"Google AI Pro""#
        let groups = #""groups":[{"name":"Gemini","buckets":[{"window":"5h","remaining_fraction":0,"reset_time":"2026-12-15T14:00:00Z"}]}]"#
        guard let live = read(plan + "," + groups), live.gemini.count == 1,
              let window = live.gemini.first, window.minutes == 300, window.remainingPercent == 0,
              window.planName == "AI Plus", window.resets != nil, live.claude.isEmpty,
              AntigravityCLI.readings(from: "{" + plan + "," + groups + "}", observed: observed) == live else {
            throw Failure(reason: "An explicit structured window wins over legacy rows, including a true zero")
        }
        guard let legacy = read(plan), legacy.gemini.first?.remainingPercent == 87,
              legacy.gemini.first?.planName == "AI Plus", legacy.claude.first?.planName == "AI Plus",
              read(#""plan_tier":"Google AI Pro""#)?.gemini.first?.planName == "AI Pro",
              read(#""description":"Google AI Pro""#)?.gemini.first?.planName == nil else {
            throw Failure(reason: "Legacy rows retain only the explicit plan from their own envelope")
        }
    }

    static func malformedReport() throws {
        for output in ["Other models\tWeekly Limit Remaining\t90%", #"{"groups":[]}"#,
                       #"{"groups":[{"name":"Other","buckets":[{"window":"5h","remaining_fraction":1}]}]}"#,
                       #"{"groups":[{"name":"Gemini","buckets":[{"window":"unknown","remaining_fraction":1}]}]}"#,
                       #"{"groups":null,"response":"Gemini\tWeekly Limit Remaining\t87%"}"#] {
            guard AntigravityCLI.readings(from: output, observed: Date()) == nil else {
                throw Failure(reason: "No usable provider window must not replace an earlier quota")
            }
        }
        for fraction in ["2", "null", #""invalid""#] {
            let json = #"{"command":{"data":{"groups":[{"name":"Gemini","buckets":[{"window":"5h","remaining_fraction":\#(fraction)}]}]}},"response":"Gemini\tWeekly Limit Remaining\t87%"}"#
            guard AntigravityCLI.readings(from: json, observed: Date()) == nil else {
                throw Failure(reason: "An invalid structured fraction cannot be replaced by the display table")
            }
        }
    }

    static func tokenCounters() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        // The first row reports input 100, output 10, cache write 5 and read 20.
        // A second valid row omits input entirely. Bad rows pair overflowing input with valid output.
        let rows = """
        CREATE TABLE steps(idx INTEGER PRIMARY KEY, metadata BLOB);
        INSERT INTO steps VALUES
          (1, X'0A0208013A020802420208034A081064180A20052814'),
          (2, X'0A0208014A021803'),
          (3, X'0A0208014A08108080808008180A'),
          (4, X'0A0208014A0D10FFFFFFFFFFFFFFFFFF01180A');
        """
        guard sqlite3_open(file.path, &db) == SQLITE_OK, sqlite3_exec(db, rows, nil, nil, nil) == SQLITE_OK else {
            throw Failure(reason: "Failed to create synthetic metering rows")
        }
        let meter = try AntigravitySource.usage(in: ReadDatabase(file))
        guard meter.invalidUsage == true, meter.events.map(\.tokens) == [135, 3],
              let event = meter.events.first, event.date == Date(timeIntervalSince1970: 3),
              event.inputTokens == 105, event.cachedTokens == 20, event.outputTokens == 10,
              event.cacheWriteTokens == 5 else {
            throw Failure(reason: "Reject damaged rows without pricing a partial request or losing valid usage")
        }
    }
}

#if !CONCERTINO_PORTABLE_TEST
final class AntigravityReportTests: XCTestCase {
    func testCommandSelection() throws { try AntigravityReportChecks.commandSelection() }
    func testReportPriority() throws { try AntigravityReportChecks.reportPriority() }
    func testMalformedReport() throws { try AntigravityReportChecks.malformedReport() }
    func testTokenCounters() throws { try AntigravityReportChecks.tokenCounters() }
}
#endif

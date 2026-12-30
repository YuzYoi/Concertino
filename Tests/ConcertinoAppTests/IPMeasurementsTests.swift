import AppKit
import Foundation
import SwiftUI
import os
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

enum IPMeasurementChecks {
    @MainActor static func timing() async throws {
        func measured(_ times: [Int]) -> SiteReport {
            SiteReport(samples: times.map { HTTPReading(milliseconds: $0, status: 200) })
        }
        let slowStart = measured([553, 55, 64, 52])
        try expect(slowStart.first == 553 && slowStart.reading?.milliseconds == 55 &&
                   slowStart.finding == .firstRequest && slowStart.variation == 11,
                   "Do not hide a slow first response or mix it into the follow-up median")
        try expect(slowStart.firstPhases.dns == nil && slowStart.firstPhases.tls == nil,
                   "Unreported phases must stay unknown")
        try expect(SiteReport(samples: slowStart.samples, firstPhases: .init(dns: 325)).dominantStage == .dns &&
                   SiteReport(samples: slowStart.samples, firstPhases: .init(dns: 225, tls: 235)).dominantStage == nil &&
                   SiteReport(samples: slowStart.samples, firstPhases: .init(tls: 301, reused: true)).dominantStage == nil,
                   "Do not guess which stage dominated when there is no majority or when the connection was reused")
        try expect(measured([150, 71, 800, 75]).finding == .variable &&
                   measured([50, 1100, 1100, 1100]).finding == .slow &&
                   measured([59, 51, 55, 53]).finding == .normal && measured([44, 98]).reading == nil,
                   "Unstable, slow, normal and partial samples must not be conflated")
        let rejected = SiteReport(samples: [HTTPReading(milliseconds: 30, status: 200), HTTPReading(milliseconds: 8, status: 403)])
        try expect(rejected.finding == .failed && rejected.reading?.status == 403 && rejected.variation == nil,
                   "Keep HTTP failures distinct from latency")
        let failures: [(URLError.Code, SiteFailure)] = [(.cannotFindHost, .lookup), (.timedOut, .timeout),
              (.cannotConnectToHost, .connection), (.secureConnectionFailed, .tls), (.notConnectedToInternet, .offline)]
        for (code, cause) in failures {
            try expect(SiteFailure(URLError(code)) == cause, "Incorrect transport failure classification")
        }
        let variable = measured([150, 71, 800, 75])
        let summary = IPMeasurements.latencySummary(for: [
            "google": slowStart, "youtube": variable, "github": measured([64, 50, 49, 51]), "facebook": rejected
        ])
        try expect(summary?.fast == 1 && summary?.median == 55 && summary?.total == NetworkDiagnostics.sites.count,
                   "A fast median alone should not count as a green signal")
        let apple = SiteReport(samples: [90, 42, 40, 41].map { HTTPReading(milliseconds: $0, status: 301) })
        let appleSummary = IPMeasurements.latencySummary(for: ["apple": apple])
        try expect(appleSummary?.fast == 1 && appleSummary?.median == 41 && appleSummary?.total == NetworkDiagnostics.sites.count &&
                   SiteCheck(["apple": apple]).attention.isEmpty,
                   "Include the Apple origin’s redirect response in the site summary without following it")
        let services = IPMeasurements.latencySummary(for: ["claude": measured([60, 45, 48, 50]),
                                                           "microsoft": measured([80, 65, 68, 69])])
        try expect(services?.fast == 2 && services?.median == 58, "Count both additional services")
        for site in NetworkDiagnostics.sites {
            guard let image = SiteIcons.images[site.id]?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw AppCheckFailure("Missing website icon for \(site.id)")
            }
            // A valid image can still be nearly invisible after converting an indexed ICO.
            let pixels = NSBitmapImageRep(cgImage: image)
            let visible = (0..<image.height).contains { y in
                (0..<image.width).contains { x in (pixels.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.7 }
            }
            try expect(visible, "The \(site.id) icon is too transparent")
        }
        for lang in AppLanguage.allCases {
            try expect(WebsiteResponseRow.context(for: slowStart, in: lang) == lang.text("First") + " 553 ms" &&
                       WebsiteResponseRow.context(for: variable, in: lang) == lang.text("Variable") &&
                       WebsiteResponseRow.context(for: measured([60, 50, 49, 51]), in: lang) == nil &&
                       WebsiteResponseRow.context(for: rejected, in: lang) == nil,
                       "Only fast-looking but anomalous rows need extra context")
            try expect(TimingDetail.summary(for: slowStart, in: lang) == lang.text("The first request took longer.") &&
                       TimingDetail.summary(for: variable, in: lang) == lang.text("Response times varied.") &&
                       TimingDetail.summary(for: measured([310, 300, 310, 320]), in: lang) == lang.text("Moderate · 300–999 ms") &&
                       TimingDetail.summary(for: measured([60, 50, 49, 51]), in: lang).isEmpty,
                       "Explain each amber signal without adding clutter to healthy results")
        }
        try assessSites()
        let commonDNS = SiteReport(samples: [], failure: .lookup)
        var reports = ["a": commonDNS, "b": commonDNS, "c": rejected, "d": rejected, "e": rejected]
        try expect(SiteDiagnosis.shared(in: reports) == nil, "HTTP rejections are not evidence of a shared network fault")
        reports["c"] = commonDNS
        try expect(SiteDiagnosis.shared(in: reports) == .dns, "Missing a joint DNS issue")
        let setup = SiteReport(samples: slowStart.samples, firstPhases: .init(tls: 325))
        reports = ["a": setup, "b": setup, "c": setup, "d": slowStart]
        try expect(SiteDiagnosis.shared(in: reports) == .setup(.tls) && SiteDiagnosis.shared(in: ["a": setup, "b": setup]) == nil,
                   "Only summarize consistent first-request bottlenecks across multiple sites")
        let load = Responsiveness(measuredAt: Date(), ipv4: 16, ipv6: nil, before: [54, 55, 56, 50, 60],
                                  downloading: [56, 60, 64], between: [51, 55, 58],
                                  uploading: [400, 410, 420], after: [52, 55, 58])
        func impact(_ base: Int, _ samples: [Int], after: Int? = nil) -> Responsiveness.Impact {
            Responsiveness.Measurement(before: Array(repeating: base, count: 3), during: samples,
                                       after: Array(repeating: after ?? base, count: 3)).impact
        }
        try expect(load.download.impact == .similar && load.upload.impact == .elevated &&
                   load.download.milliseconds == 60 && load.upload.milliseconds == 410 &&
                   impact(55, [500]) == .inconclusive && impact(55, []) == .inconclusive,
                   "Missing or sparse load samples must not suggest an improvement")
        try expect(impact(450, [674, 674]) == .similar && impact(450, [675, 675]) == .elevated &&
                   impact(55, [154, 154]) == .similar && impact(55, [155, 155]) == .elevated,
                   "Require both absolute and relative increases on slow and fast connections")
        try expect(impact(55, [50, 600]) == .unstable && impact(55, [175, 180, 54]) == .elevated &&
                   impact(55, [200, 215, 220], after: 208) == .unstable &&
                   impact(55, [56, 55, 56, 590]) == .similar &&
                   Responsiveness.Measurement(before: [55, 55, 56], during: [310, 350], after: []).impact == .inconclusive &&
                   Responsiveness.Measurement(before: [10, 180, 350], during: [470, 480], after: [178, 179, 180]).impact == .unstable,
                   "Require agreement across samples and a stable return to idle")
        let blocked = NetworkDiagnostics.probeConfiguration()
        blocked.protocolClasses = [UnavailableExit.self]
        let noBaseline = try await Responsiveness.check(configuration: blocked)
        try expect(noBaseline.idle == nil && noBaseline.ipv6 == nil && noBaseline.upload.milliseconds == nil,
                   "Do not send test payloads without a baseline")
        let model = IPMeasurements()
        blocked.protocolClasses = [PendingRequest.self]
        model.testLoad(configuration: blocked)
        let pending = model.loadTest
        model.cancelLoad()
        await pending?.value
        try expect(pending != nil && model.loadTest == nil && model.responsiveness == nil,
                   "A cancelled transfer published an invalid result")
        try await manualLoadPriority()
    }

    @MainActor private static func manualLoadPriority() async throws {
        func config(_ fixture: URLProtocol.Type) -> URLSessionConfiguration {
            let configuration = NetworkDiagnostics.probeConfiguration()
            configuration.protocolClasses = [fixture]
            return configuration
        }
        // A visit starts website probes and then reputation checks. Run test
        // must respond in both phases, even with a hanging request.
        for fixture in [PartialSites.self, InterruptedExit.self, PendingFeed.self] as [URLProtocol.Type] {
            let model = IPMeasurements()
            InterruptedExit.started.withLock { $0 = false }
            PendingFeed.started.withLock { $0 = false }
            func blocked() -> Bool {
                if fixture == InterruptedExit.self { return InterruptedExit.started.withLock { $0 } }
                if fixture == PendingFeed.self { return PendingFeed.started.withLock { $0 } }
                return !model.sites.isEmpty
            }
            let background = Task {
                await model.measure(using: URLSession(configuration: config(fixture)))
            }
            defer { background.cancel(); model.cancelLoad() }
            for _ in 0..<200 {
                if blocked() { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            try expect(model.checking && blocked(),
                       "A background probe must be pending before clicking Run test")
            PendingRequest.started.withLock { $0 = false }
            model.testLoad(configuration: config(PendingRequest.self))
            let first = model.loadTest
            model.testLoad(configuration: config(UnavailableExit.self))
            try expect(first != nil && model.loadTest == first, "One click starts immediately and coalesces duplicate starts")
            for _ in 0..<200 {
                if !model.checking && PendingRequest.started.withLock({ $0 }) { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            try expect(!model.checking && PendingRequest.started.withLock({ $0 }),
                       "Manual load test never took over from a pending IP lookup")
            await background.value
            await model.measure(using: URLSession(configuration: config(FirstExit.self)))
            try expect(model.loadTest == first && model.needsMeasurement(revision: 0),
                       "Automatic refresh interrupted the manual test")
            model.cancelLoad()
            model.testLoad(configuration: config(UnavailableExit.self))
            await first?.value
            await model.loadTest?.value
            try expect(model.loadTest == nil && model.responsiveness != nil,
                       "A cancelled test must not hide the retry result")
            await model.measure(using: URLSession(configuration: config(FirstExit.self)))
            try expect(model.isFresh(within: 60) && model.responsiveness != nil,
                       "Finishing the interrupted refresh must preserve the test report")
        }

        // Start once with only the previous grid available and once after a
        // fresh address has arrived but the last website is still pending.
        for fixture in [PendingRequest.self, PartialSites.self] as [URLProtocol.Type] {
            let model = IPMeasurements()
            await model.measure(using: URLSession(configuration: config(SecondExit.self)))
            PendingRequest.started.withLock { $0 = false }
            let background = Task {
                await model.measure(using: URLSession(configuration: config(fixture)))
            }
            defer { background.cancel(); model.cancelLoad() }
            func ready() -> Bool {
                if fixture == PendingRequest.self { return PendingRequest.started.withLock { $0 } }
                return model.addresses?.first?.ip == FirstExit.address
            }
            for _ in 0..<200 {
                if ready() { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            try expect(model.checking && ready(), "Missing interrupted exit check")
            model.testLoad(configuration: config(FirstExit.self))
            await model.loadTest?.value
            await background.value
            try expect(model.addresses?.first?.ip == SecondExit.address && model.responsiveness == nil &&
                       model.needsMeasurement(revision: 0), "Do not show a new report beside the restored old address")
            await model.measure(using: URLSession(configuration: config(UnavailableExit.self)))
            try expect(model.responsiveness == nil && model.loadStatus(in: .english) == nil,
                       "An unavailable exit can neither confirm nor contradict a new report")
            await model.measure(using: URLSession(configuration: config(FirstExit.self)))
            let report = model.responsiveness
            try expect(report?.observedIPv4 == FirstExit.address && report?.ipv4 != nil && report?.ipv6 == nil,
                       "Match the load test's own IPv4 even when IPv6 is unavailable")
            await model.measure(using: URLSession(configuration: config(UnavailableExit.self)))
            try expect(model.responsiveness == nil && model.loadStatus(in: .english) == nil,
                       "An unavailable exit must not turn a verified report into a failed test")
            await model.measure(using: URLSession(configuration: config(FirstExit.self)))
            try expect(model.responsiveness?.measuredAt == report?.measuredAt,
                       "A transient exit verification failure must not erase the report")
            await model.measure(using: URLSession(configuration: config(SecondExit.self)))
            try expect(model.responsiveness == nil && model.loadStatus(in: .english) == nil,
                       "A genuine exit change must quietly drop the old verified report")
            await model.measure(using: URLSession(configuration: config(FirstExit.self)))
            try expect(model.responsiveness == nil, "Returning to a previous IP must not resurrect an obsolete test")
        }

        let firstVisit = IPMeasurements()
        firstVisit.testLoad(configuration: config(FirstExit.self))
        await firstVisit.loadTest?.value
        await firstVisit.measure(using: URLSession(configuration: config(UnavailableExit.self)))
        try expect(firstVisit.responsiveness?.ipv4 != nil, "Keep a first-visit report until an exit is known")
        await firstVisit.measure(using: URLSession(configuration: config(FirstExit.self)))
        try expect(firstVisit.responsiveness != nil, "The first verified exit must retain the report")
        await firstVisit.measure(using: URLSession(configuration: config(SecondExit.self)))
        try expect(firstVisit.responsiveness == nil, "Do not carry a first-visit report across exit changes")

        let mismatch = IPMeasurements()
        mismatch.testLoad(configuration: config(FirstExit.self))
        await mismatch.loadTest?.value
        await mismatch.measure(using: URLSession(configuration: config(SecondExit.self)))
        try expect(mismatch.responsiveness == nil && mismatch.loadStatus(in: .english) ==
                   AppLanguage.english.text("The test could not be matched to this exit. Run it again on the current connection."),
                   "Explain why a report can't be shown after the exit changes")
        await mismatch.measure(using: URLSession(configuration: config(SecondExit.self)))
        try expect(mismatch.loadStatus(in: .english) == nil && mismatch.responsiveness == nil,
                   "A mismatch notice only belongs to the check that rejected the test")

        let recentlyChanged = IPMeasurements()
        await recentlyChanged.measure(using: URLSession(configuration: config(SecondExit.self)))
        try expect(!recentlyChanged.needsMeasurement(revision: 0), "Expected a recently verified exit")
        recentlyChanged.testLoad(configuration: config(FirstExit.self))
        await recentlyChanged.loadTest?.value
        try expect(recentlyChanged.responsiveness == nil && recentlyChanged.needsMeasurement(revision: 0) &&
                   recentlyChanged.loadStatus(in: .english) == AppLanguage.english.text("Test complete. Verifying the exit IP…"),
                   "A different measured IPv4 requires immediate verification even if the displayed IP is fresh")
        await recentlyChanged.measure(using: URLSession(configuration: config(FirstExit.self)))
        try expect(recentlyChanged.responsiveness != nil && recentlyChanged.loadStatus(in: .english) == nil,
                   "Show the report and remove its notice when the measured exit is verified")
        await recentlyChanged.measure(using: URLSession(configuration: config(SecondExit.self)))
        try expect(recentlyChanged.responsiveness == nil && recentlyChanged.loadStatus(in: .english) == nil,
                   "A report verified after the test must also expire quietly")

        let address = "203.0.113.7"
        for samples in [[address, address, address], [address, "203.0.113.8", address], [address], []] {
            LoadSamples.replies.withLock { $0 = (samples, 0, 0) }
            let model = IPMeasurements()
            model.testLoad(configuration: config(LoadSamples.self))
            await model.loadTest?.value
            let calls = LoadSamples.replies.withLock { $0 }
            let stable = samples.count == 3 && Set(samples).count == 1
            try expect(calls.v4 == min(samples.count + 1, 3) && calls.v6 == 3 &&
                       model.responsiveness?.ipv6 != nil && (model.responsiveness?.ipv4 != nil) == (samples.count == 3),
                       "Reuse the original family checks without extra requests or lost timings")
            await model.measure(using: URLSession(configuration: config(FirstExit.self)))
            try expect((model.responsiveness != nil) == stable && (model.loadStatus(in: .english) == nil) == stable,
                       "Partial, conflicting or IPv6-only observations must not identify an IPv4 exit")
            model.testLoad(configuration: config(PendingRequest.self))
            let retry = model.loadTest
            model.cancelLoad()
            await retry?.value
            try expect(model.loadStatus(in: .english) == nil && (model.responsiveness != nil) == stable,
                       "Cancelling a retry must clear the old notice and keep an already verified report")
        }
    }

    @MainActor private static func assessSites() throws {
        func report(_ ms: Int, noise: Int = 0, proxied: Bool = false) -> SiteReport {
            SiteReport(samples: [ms, ms - noise, ms, ms + noise].map { HTTPReading(milliseconds: $0, status: 200) },
                       firstPhases: .init(proxied: proxied))
        }
        let denied = SiteReport(samples: [HTTPReading(milliseconds: 72, status: 403)])
        let offline = SiteReport(samples: [], failure: .offline)
        let dns = SiteReport(samples: [], failure: .lookup)
        let cold = SiteReport(samples: [570, 92, 95, 97].map { HTTPReading(milliseconds: $0, status: 200) },
                              firstPhases: .init(tls: 367))
        let partial = SiteReport(samples: [HTTPReading(milliseconds: 90, status: 200)])
        let mixed = SiteCheck(["a": denied, "b": report(60), "c": cold, "d": partial])
        try expect(mixed.issues == ["a": .http, "c": .setup(.tls)] && mixed.focus?.symptom == .http,
                   "Do not call an HTTP error a connection failure or diagnose a partial sample")
        let colors = SiteCheck(["a": report(300), "b": report(299), "c": denied, "d": cold])
        try expect(colors.attention == ["a", "c", "d"] && SiteCheck(["a": report(360)]).focus == nil,
                   "Every amber or red light should filter, without storing a moderate latency as a failure")
        try expect(SiteCheck(["a": dns, "b": dns, "c": dns, "d": offline, "e": denied]).focus ==
                   .init(symptom: .dns, affected: 3, total: 5), "Shared evidence must outrank an isolated failure")
        try expect(SiteCheck(["a": report(245)]).focus == nil && SiteCheck([:]).focus == nil,
                   "The healthy and loading states do not need a warning")
        for lang in AppLanguage.allCases {
            let timeout = SiteCheck(["a": SiteReport(samples: [], failure: .timeout), "b": report(80)])
            try expect(timeout.focus?.label(in: lang, site: "Example", failure: .timeout) ==
                       "Example · " + lang.text("Timed out"), "Preserve the site's specific failure in the diagnosis")
            guard let focus = mixed.focus else { throw AppCheckFailure("Missing HTTP diagnosis") }
            try expect(focus.label(in: lang, site: "Example", status: 403).contains("HTTP 403") &&
                       focus.label(in: lang).contains("1/4") &&
                       Set([403, 429, 503].map { focus.guidance(in: lang, status: $0) }).count == 3,
                       "Avoid treating access controls, rate limiting and service errors as a broken network")
        }

        let healthy = Dictionary(uniqueKeysWithValues: NetworkDiagnostics.sites.map { ($0.id, report(65)) })
        let earlier = healthy.mapValues { _ in report(600) }
        let checkedAt = Date()
        let trend = SiteTrend(from: earlier, at: checkedAt.addingTimeInterval(-300), to: healthy, at: checkedAt)
        for lang in AppLanguage.allCases {
            for (width, columns) in [(CGFloat(322), false), (CGFloat(625), true)] {
                func height(_ reports: [String: SiteReport], trend: SiteTrend? = nil) -> CGFloat {
                    let board = ResponseBoard(sites: reports, checkedAt: reports.isEmpty ? nil : checkedAt,
                                              twoColumns: columns, trend: trend)
                        .environment(\.appLanguage, lang).environment(\.locale, lang.locale).frame(width: width)
                    return NSHostingView(rootView: board).fittingSize.height
                }
                let normal = height(healthy)
                try expect(normal > 0 && normal == height([:]) && normal == height(healthy, trend: trend),
                           "Refreshing site checks or adding a trend moved the next card in \(lang)")
                for failure in [SiteReport(samples: [], failure: .timeout), cold, denied, dns] {
                    var issues = healthy
                    issues["cloudflare"] = failure
                    try expect(height(issues) == normal, "A site warning resized the board at \(width) in \(lang)")
                }
            }
        }

        func reports(_ items: [SiteReport]) -> [String: SiteReport] {
            Dictionary(uniqueKeysWithValues: items.enumerated().map { (String($0.offset), $0.element) })
        }
        let start = Date()
        let baseline = Array(repeating: report(150), count: 11)
        func compare(_ from: [SiteReport], _ to: [SiteReport], age: TimeInterval = 60) -> SiteTrend? {
            SiteTrend(from: reports(from), at: start, to: reports(to), at: start.addingTimeInterval(age))
        }
        let slower = Array(repeating: report(300), count: 8) + [report(160), report(147), report(150)]
        let up = compare(baseline, slower)
        try expect(up?.delta == 150 && up?.compared == 11 && up?.agreeing == 8 &&
                   compare(slower, baseline)?.delta == -150, "Use each common site's median, preserving direction")
        try expect(compare(slower, Array(baseline.dropLast()) + [offline]) == nil,
                   "Do not headline a speedup while a previously responding site is failing")
        let dropped = Array(repeating: report(1300), count: 6) + baseline.suffix(5)
        let current = Array(repeating: offline, count: 6) + baseline.suffix(5)
        try expect(compare(Array(dropped), Array(current)) == nil && compare(baseline, slower, age: 901) == nil &&
                   compare(baseline, slower, age: -2) == nil && compare(baseline, Array(slower.prefix(4))) == nil,
                   "Stale, incomplete or disappearing slow sites must not manufacture a gain")
        for unconvincing in [report(249), report(350, proxied: true), report(270, noise: 80)] {
            try expect(compare(baseline, Array(repeating: unconvincing, count: 11)) == nil,
                       "Require a substantial change above the observed noise on the same kind of connection")
        }
        try expect(compare(Array(repeating: report(1000), count: 11), Array(repeating: report(1240), count: 11)) == nil &&
                   compare(baseline, Array(repeating: report(300), count: 7) + Array(baseline.prefix(4))) == nil,
                   "Proportional change and two-thirds agreement are both required")
    }

    @MainActor static func exitFreshness() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [IPv4Fallback.self]
        let session = URLSession(configuration: config)
        IPv4Fallback.hosts.withLock { $0 = [] }
        let exit = await NetworkDiagnostics.address(.v4, using: session)
        session.invalidateAndCancel()
        try expect(exit?.0.ip == "203.0.113.9" &&
                   IPv4Fallback.hosts.withLock({ $0 }) == ["api-ipv4.ip.sb", "api.ipify.org"],
                   "An IPv4 lookup should only contact the primary and fallback providers")

        let times = [90, 10, 40, 20].map { HTTPReading(milliseconds: $0, status: 200) }
        let failed = HTTPReading(milliseconds: 900, status: 503)
        try expect(IPMeasurements.medianLatency(times + [failed]) == 30, "Even-count latency needs both middle samples")
        try expect(IPMeasurements.medianLatency(Array(times.prefix(3))) == 40, "Odd-count latency median changed")
        try expect(IPMeasurements.medianLatency([failed]) == nil, "HTTP errors must not contribute to the median")
        try expect(WebsiteResponseRow.resultText(failed, finished: true, language: .english) == "HTTP 503"
                   && WebsiteResponseRow.resultText(nil, finished: true, language: .english) == "Failed"
                   && WebsiteResponseRow.resultText(nil, finished: false, language: .english) == "…"
                   && WebsiteResponseRow.resultText(times[0], finished: true, language: .english) == "90 ms",
                   "A rejected HTTP request, no response and a pending check must look different")
        let measurements = IPMeasurements()
        let journal = NetworkJournal()
        func refresh(_ fixture: URLProtocol.Type, revision: Int = 0) async {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [fixture]
            await measurements.measure(using: URLSession(configuration: config), revision: revision, journal: journal)
        }
        try expect(measurements.needsMeasurement(revision: 0), "The first visit needs a network reading")
        try expect(measurements.addressStatus(in: .english) == nil, "An untested exit must not show a failure")
        await refresh(UnavailableExit.self)
        try expect(measurements.addressStatus(in: .english) == "Exit IP unavailable"
                   && measurements.latencySummary != nil && measurements.needsMeasurement(revision: 0),
                   "Reachable websites must not hide an initial exit IP failure")
        await refresh(FirstExit.self, revision: 1)
        try expect(!measurements.needsMeasurement(revision: 1) && measurements.needsMeasurement(revision: 2),
                   "Returning to IP replayed a manual refresh or suppressed the next one")
        guard let originalDate = measurements.addressVerifiedAt else { throw AppCheckFailure("Missing verified exit date") }
        try expect(measurements.addresses?.first?.ip == "203.0.113.7", "Unexpected first exit")
        UnavailableExit.unexpectedHosts.withLock { $0.removeAll() }
        await refresh(UnavailableExit.self, revision: 2)
        try expect(measurements.needsMeasurement(revision: 2), "A failed manual check must retry on return")
        try expect(measurements.addresses?.first?.ip == "203.0.113.7", "Failed exit query discarded the previous IP")
        try expect(measurements.addressVerifiedAt == originalDate, "Website results advanced the exit verification timestamp")
        try expect(measurements.addressCheckFailed && !measurements.isFresh(within: 60), "Failed exit check was marked fresh")
        try expect(!measurements.sites.isEmpty && measurements.sites.values.allSatisfy { $0.reading != nil },
                   "Website fixture checks should succeed independently")
        try expect(measurements.addressStatus(in: .english)?.contains("Last verified") == true, "Missing stale-exit status")
        let unexpected = UnavailableExit.unexpectedHosts.withLock { $0.sorted() }
        try expect(unexpected.isEmpty, "Failed exit verification triggered unexpected requests: \(unexpected)")
        await refresh(SecondExit.self)
        try expect(measurements.addresses?.first?.ip == "203.0.113.8", "Newly verified exit not published")
        try expect(!measurements.addressCheckFailed && measurements.isFresh(within: 60), "New verified exit remains stale")

        let lastCompleted = measurements.sitesCheckedAt
        let entriesBeforeCancel = journal.entries.map(\.id)
        let pending = Task { await refresh(PartialSites.self) }
        for _ in 0..<200 {
            if measurements.sites.values.contains(where: { $0.reading?.status == 403 }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let partial = measurements.sites.values.contains { $0.reading?.status == 403 }
        let mixed = measurements.sites.values.contains { $0.reading?.status == 200 }
        pending.cancel()
        await pending.value
        try expect(journal.entries.map(\.id) == entriesBeforeCancel, "Cancelling a partial check created a false incident")
        try expect(partial && !mixed, "The in-progress network grid mixed new measurements with the previous run")
        try expect(measurements.sitesCheckedAt == lastCompleted && measurements.addresses?.first?.ip == "203.0.113.8"
                   && measurements.sites.count == NetworkDiagnostics.sites.count
                   && measurements.sites.values.allSatisfy { $0.reading?.status == 200 },
                   "A cancelled site check replaced the last complete network result")

        InterruptedExit.started.withLock { $0 = false }
        let interrupted = Task { await refresh(InterruptedExit.self) }
        for _ in 0..<200 {
            if InterruptedExit.started.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        interrupted.cancel()
        await interrupted.value
        try expect(InterruptedExit.started.withLock { $0 }, "The probe never reached the evidence lookup")
        try expect(!measurements.checking && !measurements.isFresh(within: 60),
                   "Returning to the IP page must resume a canceled exit lookup")
        await refresh(FirstExit.self)
        try expect(measurements.quality["203.0.113.7"] != nil && measurements.isFresh(within: 60),
                   "Exit evidence did not recover after returning to the page")
        await refresh(RejectedSites.self)
        guard case .check(.sites(let focus, 1)) = journal.entries.last?.kind else {
            throw AppCheckFailure("No incident recorded for completed HTTP failures")
        }
        try expect(focus.symptom == .http && focus.affected == NetworkDiagnostics.sites.count &&
                   journal.entries.last?.date == measurements.sitesCheckedAt,
                   "The retained report must match the published check")

        let retry = IPMeasurements()
        config.protocolClasses = [RetryExit.self]
        RetryExit.requests.withLock { $0.removeAll() }
        for (revision, count) in [(0, 1), (0, 1), (1, 2), (2, 2)] {
            await retry.measure(using: URLSession(configuration: config), revision: revision)
            let attempts = RetryExit.requests.withLock { $0 }
            try expect(attempts["ip-ranges.amazonaws.com"] == count &&
                       retry.quality["203.0.113.7"]?.typeSource == (count == 1 ? nil : "Amazon EC2"),
                       "Only a new manual refresh can retry a failed cloud feed early. Keep successful ranges.")
            try expect(attempts["www.gstatic.com"] == 1 && attempts["isc.sans.edu"] == 1 &&
                       attempts["raw.githubusercontent.com"] == 1 && attempts["www.spamhaus.org"] == 1,
                       "Manual refresh must respect server retry windows")
        }
    }
}

private class ExitFixture: URLProtocol, @unchecked Sendable {
    class var address: String? { nil }
    class var headStatus: Int { 200 }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        var code = 503, body = Data()
        if request.httpMethod == "HEAD" {
            code = Self.headStatus
        } else if url.host == "api-ipv4.ip.sb" || url.host == "api.ipify.org", let address = Self.address {
            code = 200
            body = Data(#"{"ip":"\#(address)","city":"Tokyo","country_code":"JP"}"#.utf8)
        }
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
private final class RejectedSites: ExitFixture, @unchecked Sendable { override class var headStatus: Int { 429 } }
private final class FirstExit: ExitFixture, @unchecked Sendable { override class var address: String? { "203.0.113.7" } }
private final class RetryExit: ExitFixture, @unchecked Sendable {
    override class var address: String? { FirstExit.address }
    static let requests = OSAllocatedUnfairLock(initialState: [String: Int]())
    override func startLoading() {
        let url = request.url!
        guard let host = url.host, ["ip-ranges.amazonaws.com", "www.gstatic.com", "isc.sans.edu",
                                    "raw.githubusercontent.com", "www.spamhaus.org"].contains(host)
        else { return super.startLoading() }
        let attempt = Self.requests.withLock { $0[host, default: 0] += 1; return $0[host]! }
        let amazon = host == "ip-ranges.amazonaws.com"
        if amazon && attempt == 1 { return super.startLoading() }
        let code = amazon ? 200 : (host == "isc.sans.edu" ? 429 : 503)
        let wait = host == "www.spamhaus.org" ? "Fri, 01 Jan 2100 00:00:00 GMT" : "600"
        let headers = amazon || code == 429 ? [:] : ["Retry-After": wait]
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if amazon {
            let body = #"{"prefixes":[{"service":"EC2","ip_prefix":"203.0.113.0/24"}]}"#
            client?.urlProtocol(self, didLoad: Data(body.utf8))
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}
private final class LoadSamples: ExitFixture, @unchecked Sendable {
    static let replies = OSAllocatedUnfairLock(initialState: (addresses: [String](), v4: 0, v6: 0))
    override func startLoading() {
        let url = request.url!
        let ip: String? = Self.replies.withLock { state in
            if url.host == "api6.ipify.org" {
                state.v6 += 1
                return "2001:db8::7"
            }
            guard url.host == "api.ipify.org" else { return nil }
            state.v4 += 1
            return state.addresses.isEmpty ? nil : state.addresses.removeFirst()
        }
        guard let ip else { return super.startLoading() }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"ip":"\#(ip)"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
private final class PendingRequest: ExitFixture, @unchecked Sendable {
    static let started = OSAllocatedUnfairLock(initialState: false)
    override func startLoading() { Self.started.withLock { $0 = true } }
}
private final class IPv4Fallback: ExitFixture, @unchecked Sendable {
    static let hosts = OSAllocatedUnfairLock(initialState: [String]())
    override func startLoading() {
        let url = request.url!
        Self.hosts.withLock { $0.append(url.host ?? "") }
        guard url.host == "api.ipify.org" else { return super.startLoading() }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"ip":"203.0.113.9"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
private final class PartialSites: ExitFixture, @unchecked Sendable {
    override class var address: String? { FirstExit.address }
    override func startLoading() {
        guard request.httpMethod == "HEAD" else { return super.startLoading() }
        guard let url = request.url, url.host != NetworkDiagnostics.sites[0].url.host else { return }
        let response = HTTPURLResponse(url: url, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}
private final class PendingFeed: ExitFixture, @unchecked Sendable {
    static let started = OSAllocatedUnfairLock(initialState: false)
    override class var address: String? { "203.0.113.7" }
    override func startLoading() {
        if request.url?.host == "raw.githubusercontent.com" {
            Self.started.withLock { $0 = true }
            return
        }
        super.startLoading()
    }
}
private final class InterruptedExit: ExitFixture, @unchecked Sendable {
    static let started = OSAllocatedUnfairLock(initialState: false)
    override class var address: String? { "203.0.113.7" }
    override func startLoading() {
        if request.url?.host == "ipinfo.io" {
            Self.started.withLock { $0 = true }
            return // Leave this lookup pending until the view task is canceled.
        }
        super.startLoading()
    }
}
private final class UnavailableExit: ExitFixture, @unchecked Sendable {
    static let unexpectedHosts = OSAllocatedUnfairLock(initialState: Set<String>())
    override func startLoading() {
        let host = request.url?.host ?? ""
        if request.httpMethod != "HEAD" && !["ipv4.ping0.cc", "api-ipv4.ip.sb", "api.ipify.org"].contains(host) {
            _ = Self.unexpectedHosts.withLock { $0.insert(host) }
        }
        super.startLoading()
    }
}
private final class SecondExit: ExitFixture, @unchecked Sendable { override class var address: String? { "203.0.113.8" } }

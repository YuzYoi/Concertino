import Darwin
import Foundation

public enum AntigravityCLI {
    static var executable: URL? {
        let fm = FileManager.default
        let directories = [fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path,
                           "/opt/homebrew/bin", "/usr/local/bin"] +
            (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return directories.filter({ $0.hasPrefix("/") })
            .map({ URL(fileURLWithPath: $0).appendingPathComponent("agy") })
            .first(where: {
                var info = stat()
                return stat($0.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && fm.isExecutableFile(atPath: $0.path)
            })
    }

    public struct QuotaReport: Equatable, Sendable {
        public let gemini: [Quota]
        public let claude: [Quota]
    }

    public static func fetch() -> [Quota]? { fetchReport()?.gemini }

    public static func fetchReport() -> QuotaReport? { fetchReport(localProxyPort: nil) }

    public static func fetchReport(localProxyPort: Int?) -> QuotaReport? {
        guard let executable else { return nil }
        return fetch(using: executable, localProxyPort: localProxyPort)
    }

    // Print mode can still invoke /usr/bin/open when an account needs sign-in.
    // Allow agy and its Keychain helper, but no URL launches or GUI helpers.
    static let quotaSandbox = """
        (version 1)
        (allow default)
        (deny process-exec*)
        (allow process-exec* (literal (param "CLI")) (literal "/usr/bin/security"))
        (deny lsopen)
        (deny appleevent-send)
        (deny mach-lookup (global-name "com.apple.coreservices.launchservicesd")
                          (global-name "com.apple.lsd.open"))
        """

    private static let proxies = [
        "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY",
        "http_proxy", "https_proxy", "all_proxy"
    ]
    private static let proxyKeys = proxies + [
        "CURL_CA_BUNDLE", "SSL_CERT_FILE", "NODE_EXTRA_CA_CERTS",
        "GRPC_DEFAULT_SSL_ROOTS_FILE_PATH", "PIP_CERT", "REQUESTS_CA_BUNDLE",
        "AWS_CA_BUNDLE", "npm_config_cafile"
    ]

    // The sandbox matches the physical path. Foundation can shorten /private/tmp to /tmp.
    static func physicalPath(_ url: URL) -> String? {
        guard let resolved = realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static var quotaEnvironment: [String: String] {
        var base = ProcessInfo.processInfo.environment.filter { key, _ in
            !key.hasPrefix("ANTIGRAVITY_") && !key.hasPrefix("JETSKI_") && !key.hasPrefix("AGY_")
        }
        base["CI"] = "1"
        base["NO_COLOR"] = "1"
        base.removeValue(forKey: "FORCE_COLOR")
        base.removeValue(forKey: "CLICOLOR_FORCE")
        return base
    }

    static func routing(_ environment: [String: String], localProxyPort: Int?) -> [String: String] {
        guard let port = localProxyPort, (1024...65535).contains(port),
              !proxies.contains(where: { environment[$0]?.isEmpty == false }) else { return environment }
        var result = environment
        result["HTTP_PROXY"] = "http://127.0.0.1:\(port)"
        result["HTTPS_PROXY"] = result["HTTP_PROXY"]
        return result
    }

    static func fetch(using executable: URL, timeout: TimeInterval = 20, localProxyPort: Int? = nil) -> QuotaReport? {
        guard timeout.isFinite, timeout > 0, !Task.isCancelled, let cli = physicalPath(executable) else { return nil }
        let deadline = DispatchTime.now() + timeout
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do { try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
        catch { return nil }
        defer { try? fm.removeItem(at: directory) }
        let base = quotaEnvironment
        func help(_ arguments: [String]) -> String? {
            let end = min(deadline, .now() + .seconds(2))
            return readOutput(cli: cli, arguments: arguments, deadline: end, environment: base, directory: directory)?.text
        }
        let legacy = ["--disable-slash-commands=false", "--log-file", "/dev/null", "--print-timeout", "15s"]
        let format = ["--output-format", "json"]
        var commands = [legacy + format + ["-p", "/usage"], legacy + ["-p", "/usage"]]
        if supportsUsageJSON(help) { commands.insert(["usage"] + format, at: 0) }

        // One deadline covers capability checks, old flag syntax and the
        // optional retry after a stale inherited proxy refused a connection.
        var environment = routing(base, localProxyPort: localProxyPort)
        var inheritedProxy = proxies.contains(where: { base[$0]?.isEmpty == false })
        while let arguments = commands.first {
            guard let result = readOutput(cli: cli, arguments: arguments, deadline: deadline,
                                          environment: environment, directory: directory) else { return nil }
            if result.status == 0 {
                let now = Date()
                guard let report = readings(from: result.text, observed: now),
                      (report.gemini + report.claude).contains(where: { !$0.hasEnded(at: now) }) else { return nil }
                return report
            }
            if result.status == 2 {
                commands.removeFirst()
            } else {
                guard inheritedProxy else { return nil }
                inheritedProxy = false
                for key in proxyKeys { environment.removeValue(forKey: key) }
                environment = routing(environment, localProxyPort: localProxyPort)
                guard environment != base else { return nil }
            }
        }
        return nil
    }

    // An older client can treat even "usage --help" as a user prompt.
    // A usage example or an unrelated global --output-format is insufficient.
    static func supportsUsageJSON(_ help: ([String]) -> String?) -> Bool {
        guard let main = help(["--help"]) else { return false }
        var commands = false
        for line in main.split(whereSeparator: \.isNewline) {
            if line.first?.isWhitespace != true {
                commands = line == "Available subcommands:"
                continue
            }
            guard commands, line.split(whereSeparator: \.isWhitespace) == ["usage", "Show", "account", "quota", "usage"]
            else { continue }
            guard let detail = help(["usage", "--help"]) else { return false }
            let rows = detail.split(whereSeparator: \.isNewline).map { line in
                line.split { $0.isWhitespace || "(),".contains($0) }
            }
            return rows.contains(["Usage:", "agy", "usage", "[flags]"]) && rows.contains {
                $0.first == "--output-format" && $0.contains("json")
            }
        }
        return false
    }

    static func readOutput(cli: String, arguments: [String], timeout: TimeInterval,
                           environment: [String: String]) -> (status: Int32, text: String)? {
        readOutput(cli: cli, arguments: arguments, deadline: .now() + timeout, environment: environment,
                   directory: FileManager.default.temporaryDirectory)
    }

    private static func readOutput(cli: String, arguments: [String], deadline: DispatchTime,
                                   environment: [String: String], directory: URL) -> (status: Int32, text: String)? {
        guard !Task.isCancelled, DispatchTime.now() < deadline else { return nil }
        // An anonymous file avoids pipe backpressure while waiting for a bounded CLI run.
        guard let file = tmpfile() else { return nil }
        defer { fclose(file) }
        let output = FileHandle(fileDescriptor: fileno(file), closeOnDealloc: false)
        let finished = DispatchSemaphore(value: 0)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-D", "CLI=" + cli, "-p", quotaSandbox, cli] + arguments
        process.environment = environment
        process.currentDirectoryURL = directory
        process.standardInput = FileHandle.nullDevice
        process.standardError = arguments.last == "--help" ? output : FileHandle.nullDevice
        process.standardOutput = output
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
            guard finished.wait(timeout: deadline) == .success else {
                if process.isRunning { process.terminate() }
                if finished.wait(timeout: .now() + .milliseconds(50)) == .timedOut, process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
                return nil
            }
            guard process.terminationReason == .exit else { return nil }
            guard process.terminationStatus == 0 else { return (process.terminationStatus, "") }
            let limit = 64 * 1024
            try output.seek(toOffset: 0)
            guard let data = try output.read(upToCount: limit + 1), data.count <= limit,
                  let report = String(data: data, encoding: .utf8) else { return nil }
            return (0, report)
        } catch { return nil }
    }

    private struct UsageOutput: Decodable {
        struct Command: Decodable {
            struct Report: Decodable {
                struct Group: Decodable {
                    struct Bucket: Decodable {
                        let window: String
                        let remainingFraction: Double?
                        let resetTime: String?
                    }
                    let name: String
                    let buckets: [Bucket]
                    private enum CodingKeys: String, CodingKey { case name, buckets }

                    init(from decoder: Decoder) throws {
                        let fields = try decoder.container(keyedBy: CodingKeys.self)
                        name = try fields.decode(String.self, forKey: .name)
                        if Quota.isGeminiGroup(name) {
                            buckets = try fields.decode([Bucket].self, forKey: .buckets)
                        } else {
                            // A malformed optional window must not discard the main quota.
                            var valid: [Bucket] = []
                            if var list = try? fields.nestedUnkeyedContainer(forKey: .buckets) {
                                while !list.isAtEnd {
                                    let item = try list.superDecoder()
                                    if let bucket = try? Bucket(from: item) { valid.append(bucket) }
                                }
                            }
                            buckets = valid
                        }
                    }
                }
                let groups: [Group]?
                let planName: String?
                private enum CodingKeys: String, CodingKey { case groups, planName, planTier }

                init(from decoder: Decoder) throws {
                    let fields = try decoder.container(keyedBy: CodingKeys.self)
                    // Only older envelopes without groups may use the display table.
                    // A malformed structured report must leave the last good reading intact.
                    groups = fields.contains(.groups) ? (try? fields.decode([Group].self, forKey: .groups)) ?? [] : nil
                    // An unfamiliar subscription value must not invalidate the quota windows.
                    planName = AntigravityCLI.planName(try? fields.decode(String.self, forKey: .planName))
                        ?? AntigravityCLI.planName(try? fields.decode(String.self, forKey: .planTier))
                }
            }
            let data: Report?
        }
        let command: Command?
    }

    static func planName(_ value: String?) -> String? {
        switch value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "google ai ultra", "ai ultra": "AI Ultra"
        case "google ai pro", "ai pro": "AI Pro"
        case "google ai plus", "ai plus": "AI Plus"
        case "google ai free", "free": "Free"
        default: nil
        }
    }

    private enum Pool: String {
        case gemini = "Gemini", claude = "Claude", shared = "Claude + GPT"

        init?(_ name: String) {
            if Quota.isGeminiGroup(name) { self = .gemini; return }
            switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "claude", "claude models": self = .claude
            case "claude and gpt models", "claude and gpt", "claude & gpt models": self = .shared
            default: return nil
            }
        }
    }

    static func readings(from report: String, observed: Date) -> QuotaReport? {
        let whole = ISO8601DateFormatter(), fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func reset(_ value: String) -> Date? { whole.date(from: value) ?? fractional.date(from: value) }
        var text = report
        var planName: String?
        var windows: [Pool: [Int: Quota]] = [:]
        func record(_ pool: Pool, minutes: Int, left: Double, resets: Date?) {
            var quota = Quota(minutes: minutes, usedPercent: 100 - left, resets: resets, observed: observed,
                              group: pool.rawValue, source: "Antigravity CLI")
            quota.planName = planName
            windows[pool, default: [:]][minutes] = quota
        }
        func result() -> QuotaReport? {
            guard !windows.isEmpty else { return nil }
            func sorted(_ pool: Pool) -> [Quota] {
                windows[pool]?.values.sorted { $0.minutes < $1.minutes } ?? []
            }
            // Never combine periods from two different pools.
            return QuotaReport(gemini: sorted(.gemini), claude: sorted(windows[.claude] == nil ? .shared : .claude))
        }
        if report.first(where: { !$0.isWhitespace }) == "{" {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let raw = Data(report.utf8)
            let data = (try? decoder.decode(UsageOutput.self, from: raw))?.command?.data
                ?? (try? decoder.decode(UsageOutput.Command.Report.self, from: raw))
            planName = data?.planName
            if let groups = data?.groups {
                // Use machine-readable windows instead of matching translated row names.
                // A model name, descriptive text or percentage never identifies a plan.
                for group in groups {
                    for bucket in group.buckets {
                        let minutes: Int
                        switch bucket.window {
                        case "5h": minutes = 300
                        case "weekly": minutes = 10080
                        default: continue
                        }
                        let pool = Pool(group.name)
                        guard let left = bucket.remainingFraction, (0...1).contains(left) else {
                            if pool == .gemini { return nil }
                            continue
                        }
                        guard let pool else { continue }
                        record(pool, minutes: minutes, left: left * 100, resets: bucket.resetTime.flatMap(reset))
                    }
                }
                return result()
            }
            // Earlier CLI builds only expose a tab-separated response string.
            guard let envelope = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
                  let response = envelope["response"] as? String else { return nil }
            text = response
        }
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard (3...4).contains(fields.count), !fields[0].isEmpty else { continue }
            let minutes: Int
            switch fields[1].lowercased() {
            case "five hour limit remaining": minutes = 300
            case "weekly limit remaining": minutes = 10080
            default: continue
            }
            let pool = Pool(fields[0])
            guard fields[2].hasSuffix("%"),
                  let remaining = Double(fields[2].dropLast().trimmingCharacters(in: .whitespaces)),
                  (0...100).contains(remaining) else {
                if pool == .gemini { return nil }
                continue
            }
            guard let pool else { continue }
            let resets = fields.count == 4 ? reset(fields[3]) : nil
            record(pool, minutes: minutes, left: remaining, resets: resets)
        }
        return result()
    }
}

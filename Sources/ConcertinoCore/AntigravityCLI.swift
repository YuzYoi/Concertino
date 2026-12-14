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

    public static func fetch() -> [Quota]? {
        guard let executable else { return nil }
        return fetch(using: executable)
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

    private static let proxyKeys = [
        "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY",
        "http_proxy", "https_proxy", "all_proxy",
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

    static func fetch(using executable: URL, timeout: TimeInterval = 20) -> [Quota]? {
        guard let cli = physicalPath(executable) else { return nil }
        let base = quotaEnvironment
        if let report = runUsage(cli: cli, timeout: timeout, environment: base) {
            return report
        }
        // If Concertino inherited a stale terminal/agent proxy env var (e.g. a closed local proxy),
        // retry once without proxy overrides so agy falls back to the macOS system network stack.
        let hasProxyOverride = ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"]
            .contains { !(base[$0] ?? "").isEmpty }
        guard hasProxyOverride else { return nil }
        var direct = base
        for key in proxyKeys { direct.removeValue(forKey: key) }
        return runUsage(cli: cli, timeout: timeout, environment: direct)
    }

    private static func runUsage(cli: String, timeout: TimeInterval, environment: [String: String],
                                 structured: Bool = true) -> [Quota]? {
        // An anonymous file avoids pipe backpressure while waiting for a bounded CLI run.
        guard let file = tmpfile() else { return nil }
        defer { fclose(file) }
        let output = FileHandle(fileDescriptor: fileno(file), closeOnDealloc: false)
        let finished = DispatchSemaphore(value: 0)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        // Keep /usage in print mode: older releases don't have a standalone
        // 'usage' subcommand. A bare positional argument could start a turn.
        process.arguments = ["-D", "CLI=" + cli, "-p", quotaSandbox, cli,
                             "--disable-slash-commands=false", "--log-file", "/dev/null",
                             "--print-timeout", "15s"] + (structured ? ["--output-format", "json"] : []) + ["-p", "/usage"]
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = output
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
            guard finished.wait(timeout: .now() + timeout) == .success else {
                if process.isRunning { process.terminate() }
                if finished.wait(timeout: .now() + 1) == .timedOut, process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
                return nil
            }
            guard process.terminationReason == .exit else { return nil }
            if structured && process.terminationStatus == 2 {
                return runUsage(cli: cli, timeout: timeout, environment: environment, structured: false)
            }
            guard process.terminationStatus == 0 else { return nil }
            let limit = 64 * 1024
            try output.seek(toOffset: 0)
            guard let data = try output.read(upToCount: limit + 1), data.count <= limit,
                  let report = String(data: data, encoding: .utf8) else { return nil }
            return readings(from: report, observed: Date())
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
                }
                let groups: [Group]
                let planName: String?
                private enum CodingKeys: String, CodingKey { case groups, planName, planTier }

                init(from decoder: Decoder) throws {
                    let fields = try decoder.container(keyedBy: CodingKeys.self)
                    groups = try fields.decode([Group].self, forKey: .groups)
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

    static func readings(from report: String, observed: Date) -> [Quota]? {
        let whole = ISO8601DateFormatter(), fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func reset(_ value: String) -> Date? { whole.date(from: value) ?? fractional.date(from: value) }
        var text = report
        var recognizedReport = false
        var windows: [Int: Quota] = [:]
        if report.first(where: { !$0.isWhitespace }) == "{" {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let raw = Data(report.utf8)
            if let data = (try? decoder.decode(UsageOutput.self, from: raw))?.command?.data {
                // Use machine-readable windows instead of matching translated row names.
                // A model name, descriptive text or percentage never identifies a plan.
                for group in data.groups {
                    for bucket in group.buckets {
                        let minutes: Int
                        switch bucket.window {
                        case "5h": minutes = 300
                        case "weekly": minutes = 10080
                        default: continue
                        }
                        recognizedReport = true
                        guard Quota.isGeminiGroup(group.name) else { continue }
                        guard let left = bucket.remainingFraction, (0...1).contains(left) else { return nil }
                        var quota = Quota(minutes: minutes, usedPercent: 100 - left * 100,
                                          resets: bucket.resetTime.flatMap(reset), observed: observed,
                                          group: "Gemini", source: "Antigravity CLI")
                        quota.planName = data.planName
                        windows[minutes] = quota
                    }
                }
                if recognizedReport { return windows.values.sorted { $0.minutes < $1.minutes } }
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
            let isGemini = Quota.isGeminiGroup(fields[0])
            guard fields[2].hasSuffix("%"),
                  let remaining = Double(fields[2].dropLast().trimmingCharacters(in: .whitespaces)),
                  (0...100).contains(remaining) else {
                if isGemini { return nil }
                continue
            }
            recognizedReport = true
            guard isGemini else { continue }
            let resets = fields.count == 4 ? reset(fields[3]) : nil
            windows[minutes] = Quota(minutes: minutes, usedPercent: 100 - remaining, resets: resets, observed: observed,
                                    group: "Gemini", source: "Antigravity CLI")
        }
        return recognizedReport ? windows.values.sorted { $0.minutes < $1.minutes } : nil
    }
}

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
                var isDir: ObjCBool = false
                return fm.fileExists(atPath: $0.path, isDirectory: &isDir) && !isDir.boolValue && fm.isExecutableFile(atPath: $0.path)
            })
    }

    public static func fetch() -> [Quota]? {
        guard let executable else { return nil }
        return fetch(using: executable)
    }

    // Print mode can still invoke /usr/bin/open when an account needs sign-in.
    // Allow agy and its Keychain helper, but no URL launches or GUI helpers.
    private static let quotaSandbox = """
        (version 1)
        (allow default)
        (deny process-exec*)
        (allow process-exec* (literal (param "CLI")) (literal "/usr/bin/security"))
        (deny lsopen)
        (deny appleevent-send)
        (deny mach-lookup (global-name "com.apple.coreservices.launchservicesd")
                          (global-name "com.apple.lsd.open"))
        """

    static func fetch(using executable: URL, timeout: TimeInterval = 18) -> [Quota]? {
        // An anonymous file avoids pipe backpressure while waiting for a bounded CLI run.
        guard let file = tmpfile() else { return nil }
        defer { fclose(file) }
        let output = FileHandle(fileDescriptor: fileno(file), closeOnDealloc: false)
        let finished = DispatchSemaphore(value: 0)
        let process = Process()
        let cli = executable.resolvingSymlinksInPath().standardizedFileURL.path
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-D", "CLI=" + cli, "-p", quotaSandbox, cli,
                             "--disable-slash-commands=false", "--log-file", "/dev/null",
                             "--print-timeout", "12s", "-p", "/usage"]
        var environment = ProcessInfo.processInfo.environment
        environment["CI"] = "1"
        environment["NO_COLOR"] = "1"
        environment.removeValue(forKey: "FORCE_COLOR")
        environment.removeValue(forKey: "CLICOLOR_FORCE")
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
            guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
            let limit = 64 * 1024
            try output.seek(toOffset: 0)
            guard let data = try output.read(upToCount: limit + 1), data.count <= limit,
                  let report = String(data: data, encoding: .utf8) else { return nil }
            return readings(from: report, observed: Date())
        } catch { return nil }
    }

    // The headless /usage report is tab-separated. Percentages are remaining capacity.
    static func readings(from report: String, observed: Date) -> [Quota]? {
        let whole = ISO8601DateFormatter(), fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var recognizedReport = false
        var windows: [Int: Quota] = [:]
        for line in report.split(whereSeparator: \.isNewline) {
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
            let reset = fields.count == 4 ? whole.date(from: fields[3]) ?? fractional.date(from: fields[3]) : nil
            windows[minutes] = Quota(minutes: minutes, usedPercent: 100 - remaining, resets: reset, observed: observed,
                                    group: "Gemini", source: "Antigravity CLI")
        }
        return recognizedReport ? windows.values.sorted { $0.minutes < $1.minutes } : nil
    }
}

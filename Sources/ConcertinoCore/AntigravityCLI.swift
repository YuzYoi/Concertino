import Darwin
import Foundation

public enum AntigravityCLI {
    public static func fetch() -> [Quota]? {
        let fm = FileManager.default
        let directories = [fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path,
                           "/opt/homebrew/bin", "/usr/local/bin"] +
            (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        guard let executable = directories.filter({ $0.hasPrefix("/") })
            .map({ URL(fileURLWithPath: $0).appendingPathComponent("agy") })
            .first(where: { fm.isExecutableFile(atPath: $0.path) }) else { return nil }
        return fetch(using: executable)
    }

    static func fetch(using executable: URL, timeout: TimeInterval = 18) -> [Quota]? {
        // An anonymous file avoids pipe backpressure while waiting for a bounded CLI run.
        guard let file = tmpfile() else { return nil }
        defer { fclose(file) }
        let output = FileHandle(fileDescriptor: fileno(file), closeOnDealloc: false)
        let finished = DispatchSemaphore(value: 0)
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--disable-slash-commands=false", "--log-file", "/dev/null",
                             "--print-timeout", "12s", "-p", "/usage"]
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
            let quotas = readings(from: report, observed: Date())
            return quotas.isEmpty ? nil : quotas
        } catch { return nil }
    }

    // The headless /usage report is tab-separated. Percentages are remaining capacity.
    static func readings(from report: String, observed: Date) -> [Quota] {
        let whole = ISO8601DateFormatter(), fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return report.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard (3...4).contains(fields.count), !fields[0].isEmpty else { return nil }
            let minutes: Int
            switch fields[1].lowercased() {
            case "five hour limit remaining": minutes = 300
            case "weekly limit remaining": minutes = 10080
            default: return nil
            }
            guard fields[2].hasSuffix("%"), let remaining = Double(fields[2].dropLast()),
                  (0...100).contains(remaining) else { return nil }
            let reset = fields.count == 4 ? whole.date(from: fields[3]) ?? fractional.date(from: fields[3]) : nil
            return Quota(minutes: minutes, usedPercent: 100 - remaining, resets: reset, observed: observed,
                         group: fields[0], source: "Antigravity CLI")
        }
    }
}

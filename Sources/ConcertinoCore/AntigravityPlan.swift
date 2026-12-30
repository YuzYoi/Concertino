import Darwin
import Foundation

extension AntigravityCLI {
    // Some versions only show the tier on the signed-in account line at
    // startup. Never run a prompt or send keystrokes, even at a trust dialog.
    public static func fetchPlan() -> String? { fetchPlan(localProxyPort: nil) }

    public static func fetchPlan(localProxyPort: Int?) -> String? {
        guard let executable else { return nil }
        return fetchPlan(using: executable, home: FileManager.default.homeDirectoryForCurrentUser,
                         localProxyPort: localProxyPort)
    }

    static func fetchPlan(using executable: URL, home: URL, timeout: TimeInterval = 8, localProxyPort: Int? = nil) -> String? {
        guard !Task.isCancelled, let cli = physicalPath(executable) else { return nil }
        // A private terminal lets agy paint its header without a visible window.
        // The existing quota sandbox blocks browsers, shells and desktop apps.
        var master: Int32 = -1, slave: Int32 = -1
        var size = winsize(ws_row: 36, ws_col: 160, ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&master, &slave, nil, nil, &size) == 0 else { return nil }
        defer { close(master) }
        let terminal = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        // Cover redirected profiles and symlinks as well as the home folder.
        let profile = quotaSandbox + "\n" + """
            (deny file-write*)
            (allow file-write* (literal "/dev/null") (literal "/dev/tty"))
            """
        process.arguments = ["-D", "CLI=" + cli, "-p", profile, cli, "--log-file", "/dev/null"]
        var environment = routing(quotaEnvironment, localProxyPort: localProxyPort)
        environment["TERM"] = "xterm-256color"
        process.environment = environment
        process.currentDirectoryURL = home
        process.standardInput = terminal
        process.standardOutput = terminal
        process.standardError = terminal
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return nil }
        try? terminal.close()
        defer {
            if process.isRunning {
                process.interrupt()
                if finished.wait(timeout: .now() + 1) == .timedOut, process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }

        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        var descriptor = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
        var bytes = [UInt8](repeating: 0, count: 4096)
        var banner = Data()
        while !Task.isCancelled, ContinuousClock.now < deadline, banner.count < 32 * 1024 {
            let ready = poll(&descriptor, 1, 150)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0, descriptor.revents & Int16(POLLIN) != 0 else { break }
            let count = read(master, &bytes, bytes.count)
            guard count > 0 else { break }
            banner.append(contentsOf: bytes.prefix(count))
            if bytes.prefix(count).contains(UInt8(ascii: ")")), let plan = startupPlan(in: banner) { return plan }
        }
        return nil
    }

    // The terminal can emit the subscription later as a cursor update on
    // the same line. Only the allowlisted short name leaves this function.
    static func startupPlan(in data: Data) -> String? {
        let text = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: #"\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\))"#,
                                  with: "", options: .regularExpression)
        guard let header = text.range(of: #"Antigravity CLI +v?\d+\.\d+\.\d+"#, options: .regularExpression) else { return nil }
        let rows = text[header.upperBound...].split(whereSeparator: \.isNewline)
        guard let account = rows.prefix(2).first(where: { $0.contains("@") }),
              let address = account.range(of: #"[^\s@]+@[^\s@()]+\.[^\s@()]+"#, options: .regularExpression)
        else { return nil }
        func label(_ line: Substring) -> String? {
            let value = line.trimmingCharacters(in: .whitespaces)
            guard value.first == "(", value.last == ")" else { return nil }
            return planName(String(value.dropFirst().dropLast()))
        }
        if let tier = label(account[address.upperBound...]) { return tier }
        for row in rows where row.startIndex > account.endIndex && text[text.index(before: row.startIndex)] == "\r" {
            if let tier = label(row) { return tier }
        }
        return nil
    }
}

import Darwin
import Foundation
import os
import Security

/// One headless conversation per request. The CLI owns authentication. The app
/// neither resumes a member's conversation nor supplies its workspace or keys.
public enum AntigravityGroupHost {
    // Only the callback preparing this client's first input sees the cutoff.
    // Login, a discarded launch and other conversations have separate clocks.
    @TaskLocal private static var preparationDeadline: ContinuousClock.Instant?
    public static var inputDeadline: ContinuousClock.Instant? { preparationDeadline }
    public static let startupTimeout: TimeInterval = 25
    private static let replyTimeout = 60
    private static var unavailable: SourceError { .unavailable("Couldn’t load models from the original client.") }
    private static var invalid: SourceError { .unavailable("Could not verify the group host’s response.") }
    /// The official CLI did not confirm login. No conversation was opened.
    /// A queued post can check again when its own turn is admitted.
    public struct LoginCheckFailed: Error {}
    private struct LaunchDiagnostic: Error {}
    private static func isLaunchDiagnostic(_ line: Data) -> Bool {
        guard line.count <= 1024, let text = String(data: line, encoding: .utf8)?.lowercased() else { return false }
        return text.contains("error") && text.contains("failed") && !text.contains("{") && !text.contains("[")
    }
    private typealias Object = [String: Any]

    public static func models(localProxyPort: Int? = nil) throws -> [ReplyCatalog.Model] {
        try withClient(localProxyPort: localProxyPort) { try $0.models() }
    }

    public static func reply(prompt: @escaping @Sendable () async throws -> String, model: String, effort: String, schema: Data,
                             localProxyPort: Int? = nil, waitForPost: (@Sendable () async throws -> Void)? = nil,
                             lookup: GroupHostLookup? = nil) async throws -> String {
        try await GroupHostInput.run(prepare: prompt) { cancellation, input in
            let admission = waitForPost.map { wait in
                { try GroupHostInput.wait(cancellation, wait) }
            }
            let followUp = lookup.map { ask in
                { (output: String) throws -> String? in
                    try GroupHostInput.wait(cancellation) { try await ask(output) }
                }
            }
            return try withClient(localProxyPort: localProxyPort, cancellation: cancellation) {
                try $0.reply(prompt: input, model: model, effort: effort, schema: schema, waitForPost: admission, lookup: followUp)
            }
        }
    }

    // nil keeps reading, a user event writes the next prompt, empty Data
    // closes stdin after the final result of a multi-turn request.
    typealias Runner = (Command, (Data) throws -> Data?) throws -> Void
    private static let maximumTurns = 3

    // Only cache the supported flags. The login, available models and actual
    // permission mode can change without an update to the executable.
    fileprivate struct Binary: Equatable {
        let path: String
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modified, changed: [Int]

        init?(_ path: String) {
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            self.path = path
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
            changed = [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
        }
    }
    private static let compatibility = OSAllocatedUnfairLock<Binary?>(initialState: nil)

    // Only the signed Google CLI can use the native login. Never import or
    // export an OAuth secret, run a shell, or mount a user's configuration.
    private static func officialClient(_ binary: Binary) -> Bool {
        if compatibility.withLock({ $0 == binary }) { return true }
        let requirement = #"anchor apple generic and certificate leaf[subject.OU] = "EQHXZ8M8AV" and identifier "cli""#
        var code: SecStaticCode?, rule: SecRequirement?
        let url = URL(fileURLWithPath: binary.path)
        guard SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess, let rule,
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return false }
        return SecStaticCodeCheckValidity(code, [], rule) == errSecSuccess && Binary(binary.path) == binary
    }

    static func withClient<T>(executable: URL? = AntigravityCLI.executable,
                              localProxyPort: Int? = nil, cancellation: Progress? = nil, run: Runner? = nil, _ body: (Client) throws -> T) throws -> T {
        try Task.checkCancellation()
        guard let executable, let cli = AntigravityCLI.physicalPath(executable), let binary = Binary(cli) else { throw unavailable }
        let fm = FileManager.default
        // The sandbox matches physical paths. Foundation can shorten
        // /private/var/... to /var/... even after resolving symlinks.
        guard let temporary = AntigravityCLI.physicalPath(fm.temporaryDirectory) else { throw unavailable }
        let root = URL(fileURLWithPath: temporary, isDirectory: true).appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        for name in ["home", "work", "tmp"] {
            try fm.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: false)
        }
        if run == nil, !officialClient(binary) { throw unavailable }
        let cache = run == nil ? compatibility : OSAllocatedUnfairLock<Binary?>(initialState: nil)
        let client = Client(binary: binary, root: root, cache: cache, run: run ?? launch,
                            native: run == nil, localProxyPort: localProxyPort, cancellation: cancellation)
        return try body(client)
    }

    struct Command {
        let cli: String
        let root: URL
        let arguments: [String]
        let timeout: TimeInterval
        fileprivate var trusted: Binary?
        var localProxyPort: Int?
        var cancellation: Progress?
        var multiTurn = false
        var workspace: URL { root.appendingPathComponent("work") }
        var environment: [String: String] {
            let home = root.appendingPathComponent("home").path
            return AntigravityCLI.routing(["PATH": "/usr/bin:/bin", "HOME": home, "CFFIXED_USER_HOME": home,
                                         "TMPDIR": root.path + "/tmp/", "CI": "1", "NO_COLOR": "1", "LC_ALL": "C"],
                                        localProxyPort: localProxyPort)
        }
    }

    struct Client {
        fileprivate let binary: Binary
        let root: URL
        fileprivate let cache: OSAllocatedUnfairLock<Binary?>
        let run: Runner
        let native: Bool
        let localProxyPort: Int?
        let cancellation: Progress?

        private func inspect(_ arguments: [String], timeout: TimeInterval = 5) throws -> String {
            guard Binary(binary.path) == binary else { throw unavailable }
            let help = arguments.contains("--help") || arguments.contains("help")
            let command = Command(cli: binary.path, root: root, arguments: arguments, timeout: timeout,
                                  trusted: native && !help ? binary : nil, localProxyPort: help ? nil : localProxyPort, cancellation: cancellation)
            var output = Data()
            try run(command) { line in
                guard output.count + line.count < 128 * 1024 else { throw unavailable }
                output.append(line)
                output.append(10)
                return nil
            }
            guard let text = String(data: output, encoding: .utf8) else { throw unavailable }
            return text
        }

        private func checkCompatibility() throws {
            if cache.withLock({ $0 == binary }) { return }
            // Older CLIs treated positional arguments as prompts. Never try a
            // subcommand or a permission override unless help advertises it.
            let help = try inspect(["--help"])
            func names(_ text: String) -> Set<Substring> {
                Set(text.split(whereSeparator: \.isNewline).compactMap { $0.split(whereSeparator: \.isWhitespace).first })
            }
            let required: Set<Substring> = ["help", "login", "models", "--no-server", "--settings", "--model", "--effort",
                "--input-format", "--output-format", "--json-schema", "--disable-slash-commands", "--print-timeout", "--log-file"]
            guard required.isSubset(of: names(help)), help.contains("stream-json"),
                  try names(inspect(["--no-server", "help", "login"])).contains("--status") else { throw unavailable }
            cache.withLock { $0 = binary }
        }

        private func checkLogin() throws {
            try checkCompatibility()
            _ = try inspect(["--no-server", "login", "--status"], timeout: 10)
        }

        func models() throws -> [ReplyCatalog.Model] {
            try checkLogin()
            let list = try inspect(["--no-server", "models"], timeout: 25)
            // agy can emit either a tab or a padded column between slug and title.
            let rows = list.split(whereSeparator: \.isNewline).compactMap { row -> String? in
                let fields = row.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                guard fields.count == 2 else { return nil }
                return fields.joined(separator: "\t")
            }
            let models = ReplyCatalog.antigravityModels(rows.joined(separator: "\n")).filter { !$0.efforts.isEmpty }
            guard !models.isEmpty else { throw unavailable }
            return models
        }

        func reply(prompt: () throws -> String, model: String, effort: String, schema: Data,
                   waitForPost: (() throws -> Void)? = nil,
                   lookup: ((String) throws -> String?)? = nil) throws -> String {
            do {
                return try attempt(prompt: prompt, model: model, effort: effort, schema: schema,
                                   waitForPost: waitForPost, lookup: lookup)
            } catch is LaunchDiagnostic {
                // An empty client is expendable. Never open another one for a draft.
                guard waitForPost == nil else { throw unavailable }
                // A signed-in CLI can stall or exit with a plain diagnostic
                // before init. The prompt is still in the queue. Re-open once
                // in a clean workspace and verify the entire handshake again.
                try Task.checkCancellation()
                guard cancellation?.isCancelled != true else { throw CancellationError() }
                guard Binary(binary.path) == binary else { throw unavailable }
                return try withClient(executable: URL(fileURLWithPath: binary.path), localProxyPort: localProxyPort,
                                      cancellation: cancellation, run: native ? nil : run) { fresh in
                    guard fresh.binary == binary else { throw unavailable }
                    do { return try fresh.attempt(prompt: prompt, model: model, effort: effort, schema: schema, lookup: lookup) }
                    catch is LaunchDiagnostic { throw unavailable }
                }
            }
        }

        private func attempt(prompt: () throws -> String, model: String, effort: String, schema: Data,
                             waitForPost: (() throws -> Void)? = nil,
                             lookup: ((String) throws -> String?)?) throws -> String {
            guard let expected = GroupArrangement.checkedHostSchema(schema) else { throw invalid }
            let outputSchema = String(decoding: expected, as: UTF8.self)
            // The picker reads the live catalog. On send, the client's own
            // init event confirms the effective model before we supply input.
            // Spawning a separate catalog process here doubles startup time.
            let slug = model + "-" + effort
            guard ReplyOptions.validID(model), ReplyOptions.validID(effort),
                  ReplyOptions.validID(slug), slug.range(of: #"^[a-z0-9][a-z0-9_.-]*$"#, options: .regularExpression) != nil else {
                throw SourceError.unavailable("These reply settings are unavailable in this session.")
            }
            try checkLogin()
            guard Binary(binary.path) == binary else { throw unavailable }
            let command = Command(cli: binary.path, root: root, arguments: [
                "--no-server", "--settings", settings, "--disable-slash-commands", "--log-file", "/dev/null",
                "--input-format", "stream-json", "--output-format", "stream-json", "--print-timeout", "\(replyTimeout)s",
                "--model", slug, "--json-schema", outputSchema
            ], timeout: startupTimeout + Double(replyTimeout), trusted: native ? binary : nil,
               localProxyPort: localProxyPort, cancellation: cancellation,
               multiTurn: lookup != nil && expected == GroupArrangement.hostSchema)
            var conversation: String?
            var answer: String?
            var sent = 0
            func input(_ text: String) throws -> Data {
                try Task.checkCancellation()
                guard cancellation?.isCancelled != true else { throw CancellationError() }
                guard Binary(binary.path) == binary, text.utf8.count <= 64_000,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw invalid }
                sent += 1
                return try JSONSerialization.data(withJSONObject: ["event": "user", "message": ["content": text]]) + Data([10])
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(startupTimeout))
            try run(command) { line in
                guard answer == nil, let event = GroupArrangement.hostObject(line) else {
                    guard conversation == nil, isLaunchDiagnostic(line) else { throw invalid }
                    throw LaunchDiagnostic()
                }
                switch event["event"] as? String {
                case "init":
                    guard Binary(binary.path) == binary, conversation == nil,
                          let id = event["conversation_id"] as? String, UUID(uuidString: id) != nil,
                          let info = event["init"] as? Object, info["permission_mode"] as? String == "strict",
                          info["model"] as? String == slug, info["agent"] == nil,
                          let cwd = info["cwd"] as? String, cwd.hasPrefix("/"), !cwd.contains("\0"),
                          AntigravityCLI.physicalPath(URL(fileURLWithPath: cwd)) == command.workspace.path,
                          AntigravityCLI.physicalPath(command.workspace) == command.workspace.path,
                          matchesSchema(info["json_schema"], expected) else { throw invalid }
                    conversation = id
                    if let waitForPost {
                        try waitForPost()
                        // Sign-in and the executable can change while the user types.
                        // Do not even request the post until both checks pass again.
                        try Task.checkCancellation()
                        guard cancellation?.isCancelled != true else { throw CancellationError() }
                        // The interactive client can replace files in its temporary
                        // home during startup. Run the status probe in its own
                        // empty home, never mutate or reuse the live client's files.
                        try withClient(executable: URL(fileURLWithPath: binary.path), localProxyPort: localProxyPort,
                                       cancellation: cancellation, run: native ? nil : run) { probe in
                            guard probe.binary == binary else { throw unavailable }
                            try probe.checkLogin()
                        }
                        guard ContinuousClock.now < deadline, Binary(binary.path) == binary,
                              AntigravityCLI.physicalPath(command.workspace) == command.workspace.path else { throw unavailable }
                    }
                    try Task.checkCancellation()
                    guard cancellation?.isCancelled != true else { throw CancellationError() }
                    return try $preparationDeadline.withValue(deadline) { try input(prompt()) }
                case "step_update":
                    guard let conversation, let step = event["step_update"] as? Object,
                          step["conversation_id"] as? String == conversation,
                          let type = step["step_type"] as? String, ["user_input", "agent_response", "checkpoint", "finish"].contains(type),
                          step["tool_name"] == nil, step["tool_info"] == nil, step["subagent_info"] == nil else { throw invalid }
                case "result":
                    guard let conversation, let result = event["result"] as? Object,
                          result["conversation_id"] as? String == conversation, result["status"] as? String == "SUCCESS",
                          let turns = result["num_turns"] as? NSNumber, CFGetTypeID(turns) != CFBooleanGetTypeID(),
                          !CFNumberIsFloatType(turns), turns.stringValue == String(sent), matchesSchema(result["json_schema"], expected),
                          let output = result["structured_output"] as? Object else { throw invalid }
                    guard (output["calls"] != nil) == (expected == GroupArrangement.hostSchema),
                          let decoded = GroupArrangement.hostAnswer(output, memberCount: Int.max),
                          let data = try? JSONSerialization.data(withJSONObject: output, options: .sortedKeys),
                          data.count <= 16_384 else { throw invalid }
                    let value = String(decoding: data, as: UTF8.self)
                    if !decoded.calls.isEmpty, let lookup {
                        guard sent < maximumTurns, Binary(binary.path) == binary else { throw invalid }
                        guard cancellation?.isCancelled != true else { throw CancellationError() }
                        guard let next = try lookup(value) else { throw invalid }
                        return try input(next)
                    }
                    answer = value
                    if command.multiTurn { return Data() }
                default: throw invalid
                }
                return nil
            }
            guard let answer else { throw invalid }
            return answer
        }
    }

    private static func matchesSchema(_ schema: Any?, _ expected: Data) -> Bool {
        guard let object = schema as? Object else { return false }
        return (try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys)) == expected
    }

    // Headless strict mode rejects any action requiring consent. Deny every
    // file, terminal, URL and MCP target independently of the current preset.
    private static let settings = #"{"agentMode":"","toolPermission":"strict","allowNonWorkspaceAccess":false,"enableTerminalSandbox":true,"permissions":{"deny":["read_file(*)","write_file(*)","command(*)","read_url(*)","execute_url(*)","mcp(*)"]}}"#

    // Hooks, MCP servers and plugins are discovered outside settings.json.
    // Isolate both search roots and prevent execution of external commands.
    private static let sandbox = """
        (version 1)
        (allow default)
        (deny process-exec* file-read* file-write* lsopen appleevent-send)
        (allow file-read-metadata (literal "/dev") (literal "/etc") (literal "/private") (literal "/private/etc") (literal "/var")
          (literal "/private/var") (literal "/private/var/run") (literal "/private/var/run/resolv.conf"))
        (allow file-read* (literal "/") (subpath "/System") (subpath "/usr/lib") (subpath "/Library/Apple/System")
          (subpath "/private/var/db/dyld") (subpath "/private/etc/ssl")
          (literal "/private/etc/hosts") (literal "/private/etc/resolv.conf") (literal "/dev/random") (literal "/dev/urandom")
          (literal (param "CLI")))
        (allow file-read* file-write* (subpath (param "TEMP")) (literal "/dev/null"))
        (allow process-exec* (literal (param "CLI")))
        (deny mach-lookup (global-name "com.apple.coreservices.launchservicesd") (global-name "com.apple.lsd.open"))
        """

    // A final result can omit its line break. A bare init at EOF cannot
    // accept a reply, so it must never claim the user's queued messages.
    static func finishOutput(_ line: Data, awaitingInput: Bool, multiTurn: Bool = false,
                             receive: (Data) throws -> Data?) throws {
        guard !line.isEmpty else { return }
        if awaitingInput {
            if isLaunchDiagnostic(line) { throw LaunchDiagnostic() }
            throw invalid
        }
        // A closed client cannot receive an authorized follow-up. Do not
        // invoke a lookup (which might require confirmation) at EOF.
        if multiTurn {
            guard let event = GroupArrangement.hostObject(line), event["event"] as? String == "result",
                  let result = event["result"] as? Object, let output = result["structured_output"] as? Object,
                  let calls = output["calls"] as? [Object], calls.isEmpty else { throw invalid }
        }
        if let message = try receive(line), !multiTurn || !message.isEmpty { throw invalid }
    }

    // The native client sometimes starts without ever producing its init
    // event. Only a completely silent start may take the one fresh attempt.
    // A partial frame, or even one submitted turn, must never be replayed.
    static func checkDeadline(now: TimeInterval, start: TimeInterval, deadline: TimeInterval,
                              awaitingInit: Bool, receivedBytes: Int) throws {
        guard now < deadline else { throw unavailable }
        if awaitingInit {
            if receivedBytes == 0, now - start >= 15 { throw LaunchDiagnostic() }
            if now - start >= startupTimeout { throw unavailable }
        }
    }

    static func launch(_ command: Command, receive: (Data) throws -> Data?) throws {
        func checkCancellation() throws {
            try Task.checkCancellation()
            if command.cancellation?.isCancelled == true { throw CancellationError() }
        }
        try checkCancellation()
        let process = Process()
        let input = Pipe(), output = Pipe()
        let streaming = command.arguments.contains("--input-format")
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        var policy = sandbox
        var parameters = ["-D", "CLI=" + command.cli, "-D", "TEMP=" + command.root.path]
        if let trusted = command.trusted {
            // agy asks the system helper to find the login keychain under
            // HOME. Only that Apple helper may open the native file. Nothing
            // is copied, and neither the client nor a help probe can read it.
            let fm = FileManager.default
            let relative = "Library/Keychains/login.keychain-db"
            let login = fm.homeDirectoryForCurrentUser.appendingPathComponent(relative)
            let link = command.root.appendingPathComponent("home").appendingPathComponent(relative)
            var info = stat()
            guard trusted == Binary(command.cli), officialClient(trusted),
                  lstat(login.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
                  AntigravityCLI.physicalPath(login) == login.path else { throw unavailable }
            let parent = link.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            guard AntigravityCLI.physicalPath(parent) == parent.path else { throw unavailable }
            if !fm.fileExists(atPath: link.path) { try fm.createSymbolicLink(at: link, withDestinationURL: login) }
            guard try fm.destinationOfSymbolicLink(atPath: link.path) == login.path else { throw unavailable }
            policy += """

                (allow file-read-metadata (literal (param "CLI_PARENT")))
                (allow file-read* process-exec* (literal "/usr/bin/security"))
                (with-filter (process-path "/usr/bin/security")
                    (allow file-read* (literal (param "LOGIN"))))
                (deny file-write* (literal (param "LOGIN")))
                """
            parameters += ["-D", "LOGIN=" + login.path,
                           "-D", "CLI_PARENT=" + URL(fileURLWithPath: command.cli).deletingLastPathComponent().path]
        }
        process.arguments = parameters + ["-p", policy, command.cli]
            + command.arguments
        process.currentDirectoryURL = command.workspace
        process.environment = command.environment
        process.standardInput = streaming ? input : FileHandle.nullDevice
        let status = command.arguments.last == "--status"
        process.standardOutput = status ? FileHandle.nullDevice : output
        // A denied tool can yield a success exit and a diagnostic on stderr.
        // Treat any non-protocol output during a turn as failure.
        let help = command.arguments.contains("--help") || command.arguments.contains("help")
        process.standardError = streaming || help ? output : FileHandle.nullDevice
        let start = ProcessInfo.processInfo.systemUptime
        var deadline = start + command.timeout
        let writer = input.fileHandleForWriting, reader = output.fileHandleForReading
        try checkCancellation()
        try process.run()
        if status { try? output.fileHandleForWriting.close() }
        defer {
            try? writer.close()
            try? reader.close()
            if process.isRunning {
                process.terminate()
                let end = ProcessInfo.processInfo.systemUptime + 0.15
                while process.isRunning && ProcessInfo.processInfo.systemUptime < end { Thread.sleep(forTimeInterval: 0.01) }
                if process.isRunning, kill(process.processIdentifier, SIGKILL) == 0 {
                    process.waitUntilExit()
                }
            }
        }
        var sent = 0, closed = false, total = 0
        func ready(_ fd: Int32, _ events: Int32) throws {
            var event = pollfd(fd: fd, events: Int16(events), revents: 0)
            while true {
                try checkCancellation()
                try checkDeadline(now: ProcessInfo.processInfo.systemUptime, start: start, deadline: deadline,
                                  awaitingInit: streaming && sent == 0, receivedBytes: total)
                let count = poll(&event, 1, 100)
                if count > 0 { return }
                if count < 0 && errno != EINTR { throw unavailable }
            }
        }
        // Wait for the client's init event and check the effective settings
        // before putting any of the user's message into the pipe.
        func send(_ data: Data) throws {
            try checkCancellation()
            guard streaming, !closed else { throw invalid }
            if data.isEmpty {
                guard command.multiTurn, sent > 0 else { throw invalid }
                try writer.close()
                closed = true
                return
            }
            guard sent < (command.multiTurn ? maximumTurns : 1) else { throw invalid }
            // The application may have waited for the user's approval
            // between results. Give each authorized turn its own deadline.
            if sent > 0 { deadline = ProcessInfo.processInfo.systemUptime + command.timeout }
            let fd = writer.fileDescriptor
            guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0,
                  fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw unavailable }
            sent += 1
            try data.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { throw invalid }
                var offset = 0
                while offset < bytes.count {
                    try ready(fd, POLLOUT)
                    let count = Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
                    if count > 0 { offset += count }
                    else if count == 0 || (errno != EAGAIN && errno != EINTR) { throw unavailable }
                }
            }
            if !command.multiTurn {
                try writer.close()
                closed = true
            }
        }
        var bytes = [UInt8](repeating: 0, count: 16_384)
        var line = Data()
        while true {
            try ready(reader.fileDescriptor, POLLIN)
            let count = Darwin.read(reader.fileDescriptor, &bytes, bytes.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw unavailable }
            if count == 0 { break }
            total += count
            guard total <= 1_048_576 else { throw invalid }
            for byte in bytes.prefix(count) {
                if byte != 10 { line.append(byte); continue }
                if let message = try receive(line) { try send(message) }
                line.removeAll(keepingCapacity: true)
            }
        }
        try finishOutput(line, awaitingInput: streaming && sent == 0, multiTurn: command.multiTurn, receive: receive)
        while process.isRunning {
            try checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw unavailable }
            Thread.sleep(forTimeInterval: 0.01)
        }
        if status, process.terminationReason == .exit, process.terminationStatus == 1 {
            throw LoginCheckFailed()
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0, !streaming || sent > 0 else { throw unavailable }
    }
}

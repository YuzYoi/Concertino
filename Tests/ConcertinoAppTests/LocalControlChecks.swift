import AppKit
@testable import ConcertinoCore
#if !CONCERTINO_PORTABLE_TEST
@testable import Concertino
#endif

@MainActor enum LocalControlChecks {
    private final class Decisions {
        var prompts = 0
        var opens = 0
        var accept = true
        var onShow: (() -> Void)?
    }

    static func run() async throws {
        for lang in AppLanguage.allCases {
            for action in [LocalCommand.Action.rename, .review] {
                let sheet = LocalApproval.alert(language: lang, origin: "codex", action: action,
                                                details: ["a\nb\u{202E}", "value"])
                try expect(sheet.messageText.contains("Codex") && sheet.informativeText == "a b \nvalue" &&
                           sheet.buttons.count == 2 && sheet.buttons[0].keyEquivalent.isEmpty &&
                           sheet.window.defaultButtonCell === sheet.buttons[1].cell,
                           "Control approvals preserve the source, isolate labels and never accept on Return")
            }
        }
        let id = UUID().uuidString
        let suite = "io.github.idealstarry.local-check." + id
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let socketDir = "/private/tmp/ConcertinoCheck-" + id
        let scratch = URL(fileURLWithPath: socketDir, isDirectory: true)
        let state = AppStore(defaults: defaults)
        let path = scratch.appendingPathComponent("Project").path, other = path + "-B"
        func session(_ agent: Agent) -> Session {
            Session(agent: agent, uuid: UUID().uuidString.lowercased(), title: "Design",
                    roots: [path], updated: Date(), archived: false, isChild: false,
                    isSideChat: false, projectID: agent == .antigravity ? id.lowercased() : nil,
                    sourceFile: URL(fileURLWithPath: path), antigravityOrigin: agent == .antigravity ? .desktop : nil,
                    codexDirectory: agent == .codex ? path : nil)
        }
        let one = session(.codex), two = session(.antigravity)
        var library = Library()
        library.sessions = [one, two]
        library.projects = [Project(path: path, agents: [.codex, .antigravity], sessions: [one, two]),
                            Project(path: other, agents: [.codex], sessions: [])]
        for agent in Agent.allCases { library.profiles[agent, default: Profile()].available = true }
        state.library = library
        let vps = VPSStore(defaults: defaults, logURL: scratch.appendingPathComponent("history"))
        vps.network = NetworkProxy(files: MihomoFiles(root: scratch.appendingPathComponent("Network")),
                                   script: scratch) { _ in }
        let choices = Decisions()
        let control = LocalControl(store: state, vps: vps, reveal: { choices.opens += 1 }, available: { true }) {
            _, _, _, _ in
            choices.prompts += 1
            choices.onShow?()
            return choices.accept
        }
        try control.listen(directory: socketDir)
        defer {
            control.stop()
            try? FileManager.default.removeItem(at: scratch)
        }
        try expect(LocalTransport.secure(socketDir, kind: S_IFDIR) &&
                   LocalTransport.secure(socketDir + "/control-v1", kind: S_IFSOCK), "Owner-only control socket")
        do {
            _ = try LocalControlListener(directory: socketDir) { _, _, _ in Data() }
            throw AppCheckFailure("A second listener replaced the first")
        } catch is LocalCommand.Failure {}
        let status = try LocalConsole.parse(["status"])
        let reply = try await Task.detached {
            try LocalTransport.call(status, origin: "cli", directory: socketDir)
        }.value
        let info = try JSONSerialization.jsonObject(with: reply) as? LocalCommand.Object
        try expect(info?["projects"] as? Int == 2 && choices.prompts == 0 && choices.opens == 0,
                   "CLI must report actual state without displaying a window")
        #if CONCERTINO_PORTABLE_TEST
        try await checkProcess(directory: socketDir)
        #endif
        try expect(try LocalConsole.parse(["projects", "--limit", "2"]).limit == 2, "CLI page size")
        let retired = "network.automatic"
        for catalog in [LocalCommand.help, ["tools": LocalConsole.tools]] {
            let text = String(decoding: try LocalCommand.encode(catalog), as: UTF8.self)
            try expect(!text.contains(retired) && text.contains("network.select") && text.contains("network.measure"),
                       "CLI and MCP keep manual routing and latency checks without automatic selection")
            try expect(text.contains("project.review"), "Both control catalogs expose the project review setting")
        }
        let review = try LocalConsole.parse(["project.review", "--project", path, "--value", "off"])
        try expect(review.action == .review && review.action.needsApproval && review.request != nil,
                   "Disabling review suggestions still requires explicit local approval")
        let legacy = ["action": retired, "target": "Main", "value": "on", "request_id": id]
        try expect((try? LocalCommand(legacy)) == nil, "Retired requests must fail before approval or dispatch")
        for bad in [["projects", "--limit", "0"], ["projects", "--limit", "3", "--limit", "4"],
                    ["settings", "--force", "true"], ["project.rename", "--project", path, "--value", "foo\nbar"],
                    ["read", "--session", "file:///etc/hosts"], ["open", "--target", "insights", "--project", path],
                    ["project.review", "--project", path, "--value", "yes"], ["project.review", "--value", "on"],
                    [retired, "--target", "Main", "--value", "on"], [retired, "--value", "off"],
                    ["session.move", "--target", other], ["network.proxy", "--value", "yes"]] {
            try expect((try? LocalConsole.parse(bad)) == nil, "Unexpected CLI arguments must fail")
        }
        func send(_ args: [String], succeeds: Bool = true) async throws {
            let command = try LocalConsole.parse(args)
            do {
                let bytes = try await Task.detached {
                    try LocalTransport.call(command, origin: "cli", directory: socketDir)
                }.value
                try expect(succeeds && !bytes.isEmpty, "Unexpected control success for \(command.action)")
            } catch is LocalCommand.Failure where !succeeds { return }
        }
        try await send(["open", "--target", "project", "--project", path])
        try expect(state.route == .project(path) && state.expandedFolders.contains(path) && choices.opens == 1,
                   "A shared project opens its session list")
        try await send(["open", "--target", "insights"])
        try expect(state.route == .insights && choices.opens == 2, "Insights is directly accessible from local control")
        state.workspace.networkEnabled = false
        for target in ["proxy", "ip", "vps"] {
            try await send(["open", "--target", target], succeeds: false)
        }
        try expect(state.route == .insights && choices.opens == 2 && choices.prompts == 0,
                   "Hidden network pages cannot replace the current page or reveal a window")
        state.workspace.networkEnabled = true
        try await send(["open", "--target", "unknown"], succeeds: false)
        try expect(state.route == .insights && choices.opens == 2,
                   "Unknown destinations must not change the selected page or reveal a window")
        try await send(["open", "--target", "project", "--project", other])
        try expect(state.route == .project(other) && state.expandedFolders.contains(other) && choices.opens == 3,
                   "A single-client project opens its session list")
        try await send(["open", "--target", "vps"])
        try expect(state.route == .network && state.networkTab == .proxy && state.revealVPS && choices.opens == 4,
                   "The existing VPS target should reveal the card on Proxy")
        try await send(["open", "--target", "proxy"])
        try expect(state.networkTab == .proxy && !state.revealVPS, "Ordinary Proxy navigation clears the old scroll target")
        state.select(.project(other))
        let request = ["project.rename", "--project", path, "--value", "Alpha", "--request-id", UUID().uuidString]
        choices.accept = false
        try await send(request, succeeds: false)
        choices.accept = true
        try await send(request, succeeds: false)
        try expect(choices.prompts == 1 && state.tree.label(path) != "Alpha", "Denial is final and cannot be replayed")
        choices.onShow = { state.renameProject(path, name: "User edit") }
        try await send(["project.rename", "--project", path, "--value", "Wrong"], succeeds: false)
        choices.onShow = nil
        try expect(state.tree.label(path) == "User edit", "Do not overwrite an edit made while approval is open")
        let valid = ["project.rename", "--project", path, "--value", "Alpha", "--request-id", UUID().uuidString]
        try await send(valid)
        try await send(valid, succeeds: false)
        try expect(choices.prompts == 3 && AppStore(defaults: defaults).organization.aliases[path] == "Alpha",
                   "Accepted title persists, duplicate request is refused")
        try await send(["project.merge", "--project", other, "--target", path])
        try expect(state.tree.group[other] == path, "Save local merge")
        try await send(["project.separate", "--project", other])
        try await send(["session.move", "--session", one.link.absoluteString, "--target", "standalone"])
        try expect(state.tree.standalone.first?.id == one.id, "Read back standalone placement")
        try await send(["session.move", "--session", one.link.absoluteString, "--target", other])
        try expect(state.tree.list(other).first?.id == one.id && state.sessionsByID[one.id]?.roots == [path],
                   "Local move must preserve the original directory")
        try await send(["session.link", "--session", one.link.absoluteString, "--target", two.link.absoluteString])
        try await send(["session.unlink", "--session", one.link.absoluteString, "--target", two.link.absoluteString])
        try expect(!state.isLinked(one, two), "Wait for the link write to finish")
        try await send(["settings.appearance", "--value", "dark"])
        try await send(["settings.chart", "--value", "heatmap"])
        try await send(["settings.color", "--target", "codex", "--value", "#8364CC"])
        try await send(["settings.language", "--value", "ja"])
        try expect(state.language == .japanese && state.appearance == .dark && state.activityChartStyle == .grid &&
                   state.profileAccent(for: .agent(.codex)).rgb == 0x8364CC, "Edit the real app stores")
        let before = choices.prompts
        for action in ["profiles", "network", "vps", "nodes", "rules"] { try await send([action]) }
        try await send(["network.proxy", "--value", "on"], succeeds: false)
        try await send(["project.review", "--project", path, "--value", "on"], succeeds: false)
        try await send(["project.review", "--project", path, "--value", "off"], succeeds: false)
        try await send(["settings.color", "--target", "codex", "--value", "#1122"], succeeds: false)
        try expect(before == choices.prompts, "Invalid actions and reports never request approval")
        let drop = try LocalConsole.parse(["settings.appearance", "--value", "light"])
        do {
            _ = try await control.handle(drop, origin: "cli", connected: { false })
            throw AppCheckFailure("Disconnected caller executed a change")
        } catch is LocalCommand.Failure {}
        try expect(state.appearance == .dark && choices.prompts == before, "Disconnected changes must be rejected")
    }

    #if CONCERTINO_PORTABLE_TEST
    private static func checkProcess(directory: String) async throws {
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        try await Task.detached {
            let child = Process(), pipe = Pipe()
            child.executableURL = executable
            child.arguments = ["--check-local-peer", directory]
            child.standardOutput = pipe
            try child.run()
            let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
            child.waitUntilExit()
            guard child.terminationStatus == 0, let data = try JSONSerialization.jsonObject(with: bytes) as? LocalCommand.Object,
                  data["projects"] as? Int == 2 else { throw AppCheckFailure("Installed executable must work across processes") }
            let foreign = Process()
            foreign.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            foreign.arguments = ["-c", """
            import json,socket,sys
            s=socket.socket(socket.AF_UNIX)
            s.settimeout(4)
            s.connect(sys.argv[1]+'/control-v1')
            buf=json.dumps(dict(origin='cli',command=dict(action='status'))).encode()
            try:
                s.sendall(len(buf).to_bytes(4,'big')+buf)
                assert s.recv(4)==b''
            except (ConnectionResetError, BrokenPipeError):
                pass
            """, directory]
            try foreign.run()
            foreign.waitUntilExit()
            guard foreign.terminationStatus == 0 else { throw AppCheckFailure("Foreign executable accepted") }
        }.value
    }
    #endif
}

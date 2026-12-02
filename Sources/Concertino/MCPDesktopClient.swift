import AppKit
import Combine
import ConcertinoCore

@MainActor
struct MCPDesktopClient {
    let url: URL
    let running: NSRunningApplication?

    static func bundleID(for agent: Agent) -> String {
        agent == .codex ? "com.openai.codex" : "com.google.antigravity"
    }

    static func locate(_ identifier: String, installedAt installed: URL?) -> Self? {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        if let app = apps.first(where: { !$0.isTerminated && $0.bundleURL != nil }), let url = app.bundleURL {
            return Self(url: url, running: app)
        }
        return installed.map { Self(url: $0, running: nil) }
    }

    var name: String { url.deletingPathExtension().lastPathComponent }

    func open() async throws {
        if let running, !running.isTerminated {
            guard running.terminate() else { throw LaunchError.quit }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(20))
            while !running.isTerminated {
                guard clock.now < deadline else { throw LaunchError.quit }
                try await Task.sleep(for: .milliseconds(150))
            }
        }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = false
        do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: options) }
        catch { throw LaunchError.open }
    }

    enum LaunchError: String, Error {
        case quit = "%@ did not quit. Finish any open prompts and try again."
        case open = "Could not open %@."
    }
}

/// An explicit restart continues through reopening even if Settings is dismissed mid-quit.
@MainActor
final class MCPClientLaunches: ObservableObject {
    static let shared = MCPClientLaunches()
    @Published private(set) var pending: Set<Agent> = []

    func perform(_ client: MCPDesktopClient, for agent: Agent) async throws {
        guard !MCPConnection.isLive(agent), pending.insert(agent).inserted else { return }
        defer { pending.remove(agent) }
        try await client.open()
        // Give the newly opened client a chance to initialize its MCP transport before
        // offering Restart again. Only the live transport can turn the indicator green.
        for _ in 0..<20 {
            if MCPConnection.isLive(agent) { break }
            try await Task.sleep(for: .milliseconds(250))
        }
    }
}

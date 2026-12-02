import SwiftUI
import ConcertinoCore

struct MCPSettingsSection: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "Concertino MCP").font(.headline)
            ForEach(Agent.allCases, id: \.self) { agent in
                MCPClientRow(agent: agent)
            }
        }
    }
}

private actor MCPSettingsReader {
    private let registration = MCPRegistration(executable: Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
    private var stamp: FileStamp?
    private var cached: Result<MCPRegistrationState, Error>?

    private struct FileStamp: Equatable {
        let modified: Date?
        let inode: UInt64?
    }

    func state(for agent: Agent, connect: Bool, recheck: Bool) throws -> MCPRegistrationState {
        let path = registration.configFile(agent).path
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let current = FileStamp(modified: attributes?[.modificationDate] as? Date,
                                inode: (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value)
        if !connect && !recheck && stamp == current, let cached { return try cached.get() }
        let state = Result { try registration.registration(agent, connect: connect) }
        stamp = current
        cached = state
        return try state.get()
    }
}

private struct MCPClientRow: View {
    let agent: Agent
    @Environment(\.appLanguage) private var lang
    @ViewState private var reader = MCPSettingsReader()
    @ViewState private var state: MCPRegistrationState?
    @ViewState private var live = false
    @ViewState private var busy = false
    @ViewState private var error: String?
    @ViewState private var showError = false
    @ViewState private var revision = 0
    @ViewState private var retryWrite = false
    @ObservedObject private var launches = MCPClientLaunches.shared
    @ViewState private var client: MCPDesktopClient?
    @ViewState private var launchError: String?

    var body: some View {
        HStack(spacing: 8) {
            AgentIcon(agent: agent, size: 16)
            Text(verbatim: agent.name)
            Spacer()
            if busy || launches.pending.contains(agent) || (state == nil && error == nil) {
                ProgressView().controlSize(.small).accessibilityLabel(lang.text("Connecting…"))
            } else if let error {
                Button(lang.text("Unavailable")) { showError = true }
                    .help(lang.text(error))
            } else if state == .ready {
                if live {
                    HStack(spacing: 5) {
                        Circle().fill(.green).frame(width: 6, height: 6)
                        Text(lang.text("Connected"))
                    }
                    .font(.callout).foregroundStyle(.secondary)
                } else if let client {
                    Button(lang.text(client.running == nil ? "Open" : "Restart")) {
                        Task {
                            do { try await launches.perform(client, for: agent) }
                            catch {
                                let reason = error as? MCPDesktopClient.LaunchError ?? .open
                                launchError = lang.text(reason.rawValue, client.name)
                                showError = true
                            }
                        }
                    }
                    .help(lang.text(client.running == nil ? "Open %@ to load Concertino MCP." : "Quit and reopen %@ to load Concertino MCP.", client.name))
                } else {
                    Text(lang.text("Configured")).font(.callout).foregroundStyle(.secondary)
                        .help(lang.text("Open a new %@ session to load Concertino MCP.", agent.name))
                }
            } else {
                Button(lang.text(state == .repair ? "Repair" : "Connect")) {
                    busy = true
                    revision += 1
                }
            }
        }
        .frame(minHeight: 24)
        .controlSize(.small).buttonBorderShape(.capsule)
        .task(id: revision) {
            let identifier = MCPDesktopClient.bundleID(for: agent)
            let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
            var connect = busy
            var recheck = true
            while !Task.isCancelled {
                do {
                    let value = try await reader.state(for: agent, connect: connect, recheck: recheck)
                    guard !Task.isCancelled else { return }
                    retryWrite = false
                    state = value
                    error = nil
                    live = value == .ready && MCPConnection.isLive(agent)
                    if value == .ready && !live {
                        client = MCPDesktopClient.locate(identifier, installedAt: installed)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self.error = (error as? MCPRegistration.Problem)?.rawValue ?? "The MCP configuration could not be read."
                    if connect { retryWrite = true; showError = true }
                }
                busy = false
                recheck = false
                connect = false
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
        .alert(lang.text("Concertino MCP · %@", agent.name), isPresented: $showError) {
            if launchError == nil {
                Button(lang.text("Try again")) { busy = retryWrite; error = nil; revision += 1 }
            }
            Button(lang.text("OK"), role: .cancel) { launchError = nil }
        } message: { Text(launchError ?? lang.text(error ?? "")) }
    }
}

import Foundation

enum UpdateChannel: String, CaseIterable, Sendable {
    case stable, beta
    var title: String { self == .stable ? "Stable" : "Beta" }
    static let key = "appUpdateChannel"

    static func load(_ defaults: UserDefaults, checkout: Bool = AppUpdate.isCheckout) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? (checkout ? .beta : .stable)
    }
}

/// Only an explicit check reaches GitHub. The channel is a preference, not a Git checkout.
struct AppUpdate: Decodable, Equatable, Sendable {
    enum Status: String, Decodable {
        case current, ahead, available, noPublicRelease, rateLimited, needsLogin, failed
        case preparing, changed, signing, buildFailed, stopped
    }
    let status: Status
    var version: String?
    var commit: String?

    static var isCheckout: Bool {
        let app = Bundle.main.bundleURL
        let build = app.deletingLastPathComponent()
        return app.lastPathComponent == "Concertino.app" && build.lastPathComponent == "build" &&
            FileManager.default.fileExists(atPath: build.deletingLastPathComponent().appendingPathComponent(".git").path)
    }

    static func check(_ channel: UpdateChannel) async -> Self {
        if channel == .stable, AppRelease.current?.publicUpdates == true {
            switch await ReleaseCheck.checkApp() {
            case .current: return Self(status: .current)
            case .available(let version): return Self(status: .available, version: version)
            case .noPublicRelease: return Self(status: .noPublicRelease)
            case .rateLimited: return Self(status: .rateLimited)
            case .failed: return Self(status: .failed)
            }
        }
        return await execute(["check", channel.rawValue])
    }

    static func install(_ channel: UpdateChannel, commit: String) async -> Self {
        guard isCheckout, validCommit(commit) else { return Self(status: .stopped) }
        return await execute(["install", channel.rawValue, commit, String(ProcessInfo.processInfo.processIdentifier)])
    }

    static func validCommit(_ value: String) -> Bool {
        value.utf8.count == 40 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func execute(_ arguments: [String]) async -> Self {
        let failed = Self(status: arguments.first == "check" ? .failed : .stopped)
        guard let script = AppResources.bundle.url(forResource: "AppUpdates", withExtension: "py", subdirectory: "Probe")
        else { return failed }
        // The helper has bounded fetches and returns one small status object, never credentials.
        // Once a relay owns traffic, its lifetime is independent of this process and dialog.
        return await Task.detached(priority: .utility) {
            let command = Process(), pipe = Pipe()
            command.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            command.arguments = ["-I", "-B", script.path] + arguments
            command.currentDirectoryURL = FileManager.default.temporaryDirectory
            command.standardInput = FileHandle.nullDevice
            command.standardOutput = pipe
            command.standardError = FileHandle.nullDevice
            do {
                try command.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                command.waitUntilExit()
                guard command.terminationStatus == 0, data.count <= 1024 else { return failed }
                let reply = try JSONDecoder().decode(Self.self, from: data)
                if reply.status == .available {
                    guard let commit = reply.commit, validCommit(commit), reply.version != nil else { return failed }
                }
                return reply
            } catch { return failed }
        }.value
    }
}

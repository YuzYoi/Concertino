import CryptoKit
import Darwin
import Foundation

public enum DesktopProjectConnection: Equatable, Sendable {
    case missing, conflict, recoverable(String), available(String), offline(String), update(String), connected(String)

    public var unavailableReason: String? {
        switch self {
        case .missing: return "Add this folder to Projects in Antigravity Desktop."
        case .conflict: return "Check this folder’s project and existing connection in Antigravity Desktop."
        default: return nil
        }
    }

    func connectionTarget() throws -> String {
        switch self {
        case .recoverable(let id), .available(let id), .offline(let id), .update(let id), .connected(let id): return id
        default: throw SourceError.unavailable(unavailableReason ?? "The Antigravity project has changed.")
        }
    }

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public static func revision(of helper: URL?) -> String? {
        guard let helper, let data = try? Data(contentsOf: helper) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func status(path: String, revision: String?) -> Self {
        statuses(paths: [path], revision: revision)[path] ?? .missing
    }

    public static func statuses(paths: [String], revision: String?) -> [String: Self] {
        guard !paths.isEmpty else { return [:] }
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity")
        let enabled = DesktopAgentTurn.configuredProjects()
        var projects: [String: [AntigravitySource.FolderConfig]] = [:]
        for project in AntigravitySource.folderProjects(at: root) where UUID(uuidString: project.id) != nil {
            for folder in Set(project.folders) { projects[folder, default: []].append(project) }
        }
        return paths.reduce(into: [:]) { states, path in
            let matches = canonicalRoot(path).flatMap { projects[$0] } ?? []
            states[path] = resolve(matches, enabled: enabled, root: root, revision: revision)
        }
    }

    static func resolve(_ matches: [AntigravitySource.FolderConfig], enabled: Set<String>, root: URL, revision: String?) -> Self {
        let configured = matches.filter { enabled.contains($0.id) }
        let candidates = configured.isEmpty ? matches.filter { $0.sidecar == nil || $0.sidecar?.sidecarId == "concertino-" + $0.id } : configured
        guard !matches.isEmpty else { return .missing }
        if candidates.isEmpty, matches.count == 1, let copy = matches.first,
           let name = copy.sidecar?.sidecarId, name.hasPrefix("concertino-"),
           let owner = UUID(uuidString: String(name.dropFirst("concertino-".count))) {
            let id = owner.uuidString.lowercased()
            let file = root.deletingLastPathComponent().appendingPathComponent("config/projects/\(id).json")
            if name == "concertino-" + id, owner != UUID(uuidString: copy.id),
               !FileManager.default.fileExists(atPath: file.path) { return .recoverable(id) }
        }
        guard candidates.count == 1, let project = candidates.first else { return .conflict }
        let id = project.id
        let name = "concertino-" + id
        guard project.sidecar == nil || project.sidecar?.sidecarId == name else { return .conflict }
        guard !configured.isEmpty else { return .available(id) }
        let config = root.deletingLastPathComponent().appendingPathComponent("config")
        let script = config.appendingPathComponent("sidecars/" + name + "/bridge.py")
        if let revision, Self.revision(of: script) != revision { return .update(id) }
        guard project.sidecar?.sidecarId == name else { return .offline(id) }
        let grants = Set(project.permissionGrants?.permissionGrants?.allow ?? [])
        guard grants.isSuperset(of: ProjectMCPGrants.rules),
              !ProjectMCPGrants.hasManagedReadGrants(project: id, config: config) else { return .update(id) }
        do {
            let liveRevision = try DesktopAgentTurn.checkWorker(project: id)
            return revision == nil || liveRevision == revision ? .connected(id) : .offline(id)
        } catch { return .offline(id) }
    }

    public static func setEnabled(_ enabled: Bool, path: String, id expected: String?, helper: URL) throws {
        let id = try expected ?? status(path: path, revision: nil).connectionTarget()
        guard UUID(uuidString: id) != nil else { throw SourceError.unavailable("Invalid project ID.") }
        // Installation can keep reconciling the binding for several seconds. Finish it
        // before applying a disconnect from another Concertino process.
        try SessionLinks.withLock(at: SessionLinks.supportDirectory.appendingPathComponent("ProjectConnections/" + id)) {
            let current = status(path: path, revision: revision(of: helper))
            if current == (enabled ? .connected(id) : .available(id)) { return }
            guard try current.connectionTarget() == id else {
                throw SourceError.unavailable("The Antigravity project has changed.")
            }
            if enabled {
                try install(path: path, id: id, helper: helper, restoreProject: current == .recoverable(id))
                let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/config")
                try ProjectMCPGrants.set(true, project: id, config: config)
            } else {
                let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/config")
                try disable(id: id, in: config)
            }
        }
    }

    static func install(path: String, id: String, helper: URL, restoreProject: Bool = false) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        task.arguments = [helper.path, "install", id, "--folder", path] + (restoreProject ? ["--restore-project"] : [])
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        task.standardError = errors
        try task.run()
        let details = errors.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        if task.terminationReason == .exit, task.terminationStatus == 0 { return }
        if task.terminationReason == .exit, task.terminationStatus == 2 {
            throw SourceError.unavailable("The configuration was saved, but Antigravity Desktop did not respond. Open Antigravity Desktop and try again.")
        }
        let reason = String(decoding: details, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        throw SourceError.unavailable(reason.isEmpty ? "The project connection helper stopped unexpectedly." : reason)
    }

    static func disable(id: String, in config: URL) throws {
        // Coordinate the read/modify/write with DesktopSidecar.py's installer.
        let fd = open(config.appendingPathComponent(".concertino-sidecars.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SourceError.unavailable("Could not open the project connection settings.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw SourceError.unavailable("Could not lock the project connection settings.") }
        let file = config.appendingPathComponent("config.json")
        let original = try Data(contentsOf: file)
        let name = "concertino-" + id
        guard var settings = try JSONSerialization.jsonObject(with: original) as? [String: Any],
              var sidecars = settings["sidecars"] as? [String: Any],
              var entry = sidecars[name] as? [String: Any], entry["projectId"] as? String == id else {
            throw SourceError.unavailable("The Antigravity project has changed.")
        }
        try ProjectMCPGrants.set(false, project: id, config: config)
        entry["enabled"] = false
        sidecars[name] = entry
        settings["sidecars"] = sidecars
        let updated = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        guard try Data(contentsOf: file) == original else { throw SourceError.unavailable("The Antigravity settings have changed.") }
        try updated.write(to: file, options: .atomic)
    }
}

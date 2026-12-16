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
        return resolve(AntigravitySource.folderProjects(at: root), paths: paths,
                       enabled: DesktopAgentTurn.configuredProjects(), root: root, revision: revision)
    }

    static func resolve(_ records: [AntigravitySource.FolderConfig], paths: [String], enabled: Set<String>,
                        root: URL, revision: String?) -> [String: Self] {
        var projects: [String: [AntigravitySource.FolderConfig]] = [:]
        var copyCounts: [String: Int] = [:]
        for project in records {
            // The installer checks every copy of the owner, including other folders.
            if let owner = project.automationCopyOwner { copyCounts[owner, default: 0] += 1 }
            guard UUID(uuidString: project.id) != nil else { continue }
            for folder in Set(project.folders) { projects[folder, default: []].append(project) }
        }
        return paths.reduce(into: [:]) { states, path in
            let matches = IndexedPath.root(path).flatMap { projects[$0] } ?? []
            states[path] = connection(matches, enabled: enabled, copyCounts: copyCounts, root: root, revision: revision)
        }
    }

    private static func connection(_ matches: [AntigravitySource.FolderConfig], enabled: Set<String>,
                                   copyCounts: [String: Int], root: URL, revision: String?) -> Self {
        let originals = matches.filter { $0.automationCopyOwner == nil }
        if originals.isEmpty {
            // An automation copy can outlive both its project and its connection.
            // Only an enabled binding to the original authorizes offering recovery.
            guard let id = matches.compactMap(\.automationCopyOwner).first(where: enabled.contains) else { return .missing }
            let file = root.deletingLastPathComponent().appendingPathComponent("config/projects/\(id).json")
            guard !FileManager.default.fileExists(atPath: file.path) else { return .missing }
            guard matches.count == 1, copyCounts[id] == 1, let copy = matches.first,
                  copy.sidecar?.sidecarId == "concertino-" + id, Set(copy.folders).count == 1 else { return .conflict }
            return .recoverable(id)
        }
        let configured = originals.filter { enabled.contains($0.id) }
        let candidates = configured.isEmpty ? originals.filter { $0.sidecar == nil || $0.sidecar?.sidecarId == "concertino-" + $0.id } : configured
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

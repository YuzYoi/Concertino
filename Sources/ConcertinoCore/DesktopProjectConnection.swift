import CryptoKit
import Foundation

public enum DesktopProjectConnection: Equatable, Sendable {
    case missing, conflict, available(String), offline(String), update(String), connected

    public static func revision(of helper: URL?) -> String? {
        guard let helper, let data = try? Data(contentsOf: helper) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func status(path: String, revision: String?) -> Self {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity")
        guard let folder = canonicalRoot(path) else { return .missing }
        let matches = AntigravitySource.folderProjects(at: root).filter {
            UUID(uuidString: $0.id) != nil && $0.folders.contains(folder)
        }
        let configured = matches.filter { DesktopAgentTurn.configured(project: $0.id) }
        let candidates = configured.isEmpty ? matches.filter { $0.sidecar == nil || $0.sidecar?.sidecarId == "concertino-" + $0.id } : configured
        guard !matches.isEmpty else { return .missing }
        guard candidates.count == 1, let project = candidates.first else { return .conflict }
        let id = project.id
        let name = "concertino-" + id
        guard project.sidecar == nil || project.sidecar?.sidecarId == name else { return .conflict }
        guard !configured.isEmpty else { return .available(id) }
        let script = root.deletingLastPathComponent().appendingPathComponent("config/sidecars/" + name + "/bridge.py")
        if let revision, Self.revision(of: script) != revision { return .update(id) }
        guard project.sidecar?.sidecarId == name else { return .offline(id) }
        do {
            let liveRevision = try DesktopAgentTurn.checkWorker(project: id)
            return revision == nil || liveRevision == revision ? .connected : .offline(id)
        } catch { return .offline(id) }
    }

    public static func connect(path: String, id: String, helper: URL) throws {
        let current = status(path: path, revision: revision(of: helper))
        guard [.available(id), .update(id), .offline(id)].contains(current) else {
            if current == .connected { return }
            throw SourceError.unavailable("The Antigravity project has changed.")
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        task.arguments = [helper.path, "install", id, "--folder", path]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        task.standardError = errors
        try task.run()
        let details = errors.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        // Exit 2 means configuration was saved while the desktop runtime was offline.
        guard [0, 2].contains(task.terminationStatus) else {
            throw SourceError.unavailable(String(decoding: details, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}

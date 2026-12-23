import Foundation

/// Change only the official project association. A thread keeps its original
/// working directory, transcript and ID. Never write the desktop database.
public struct CodexProjectMove: Sendable, Equatable {
    public enum Failure: Error { case unavailable, changed, unverified }
    private let id: String
    private let original: String?
    private let directory: String
    private let projectID: String?
    public let destination: String

    public init?(session: Session, destination: String, library: Library) {
        guard session.agent == .codex, !session.isCodexCLI,
              let directory = session.replyDirectory(), !directory.isEmpty else { return nil }
        if destination.isEmpty {
            guard session.codexProjectID != nil else { return nil }
            projectID = nil
        } else {
            guard let ids = library.codexProjectIDs[destination], ids.count == 1,
                  let target = ids.first, !target.isEmpty, target != session.codexProjectID,
                  !library.codexProjectIDs.contains(where: { $0.key != destination && $0.value.contains(target) })
            else { return nil }
            projectID = target
        }
        self.destination = destination
        self.directory = directory
        original = session.codexProjectID
        id = session.uuid
    }

    public func apply(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                      codexHome: URL = LocalIndex.codexDirectory()) throws {
        guard let executable = CodexAppServer.executable(home: home) else { throw Failure.unavailable }
        let server = try CodexAppServer(command: executable, home: home, codexHome: codexHome)
        defer { server.close() }
        try server.initialize(experimental: true)
        try apply { method, params in try server.request(method, params, timeout: 6) }
    }

    typealias Object = [String: Any]
    func apply(request: (String, Object) throws -> Object) throws {
        func matches(_ result: Object, project: String?, checkIdle: Bool = false) -> Bool {
            guard let thread = result["thread"] as? Object, thread["id"] as? String == id,
                  let cwd = thread["cwd"] as? String, IndexedPath.root(cwd) == directory,
                  thread["projectId"] is String || thread["projectId"] is NSNull,
                  thread["projectId"] as? String == project else { return false }
            if checkIdle {
                guard let status = thread["status"] as? Object, let type = status["type"] as? String,
                      type == "idle" || type == "notLoaded" else { return false }
            }
            return true
        }
        if let projectID {
            let result = try request("project/read", ["projectId": projectID])
            guard let project = result["project"] as? Object, project["id"] as? String == projectID,
                  let roots = project["roots"] as? [Object], roots.count == 1,
                  let path = roots[0]["path"] as? String, IndexedPath.root(path) == destination
            else { throw Failure.changed }
        }
        let read: Object = ["threadId": id, "includeTurns": false]
        guard matches(try request("thread/read", read), project: original, checkIdle: true)
        else { throw Failure.changed }
        // Do not replay a request after a timeout. Its write might have committed.
        do {
            let updated = try request("thread/metadata/update", ["threadId": id, "projectId": projectID ?? ""])
            guard matches(updated, project: projectID),
                  matches(try request("thread/read", read), project: projectID) else { throw Failure.unverified }
        } catch { throw Failure.unverified }
    }
}

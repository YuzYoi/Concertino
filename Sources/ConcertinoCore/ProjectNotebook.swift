import Foundation

public struct ProjectNote: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case decision = "Decision", resolved = "Resolved", next = "To do"
    }
    public private(set) var id: UUID
    public let sessionID: String
    public let address: MessageAddress?
    public var text: String
    public var kind: Kind
    /// A permission to offer this note in a local draft. No agent reads this file.
    public var recipients: Set<Agent>
    public fileprivate(set) var replacedBy: UUID?
    public fileprivate(set) var updated: Date

    public init(session: Session, message: Message? = nil, text: String, kind: Kind) {
        id = UUID()
        sessionID = session.id
        address = message.map { MessageAddress(session: session, message: $0) }
        self.text = text
        self.kind = kind
        recipients = []
        updated = Date()
    }

    public var agent: Agent? { Agent(rawValue: String(sessionID.prefix { $0 != "/" })) }
    /// Keep in-progress edits when reloading a concurrent change. Never
    /// overwrite or revive the remote edit or inherit its sharing choices.
    public func reloaded(from previous: ProjectNotebook, to current: ProjectNotebook) -> Self {
        guard previous.notes.first(where: { $0.id == id }) != current.notes.first(where: { $0.id == id }) else {
            return self
        }
        var draft = self
        draft.id = UUID()
        draft.recipients = []
        draft.replacedBy = nil
        return draft
    }

    public var canSave: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= 800
            && text.utf8.count <= 8192 && !text.utf8.contains(0) && agent != nil
            && (address == nil || address?.sessionID == sessionID)
    }
}

/// User-curated project data is separate from rolling summaries and transcript caches.
/// Compare the original snapshot under lock so two open windows cannot lose each other's edits.
public struct ProjectNotebook: Codable, Equatable, Sendable {
    public enum Change: Sendable {
        case save(ProjectNote, replaces: UUID? = nil)
        case remove(UUID)
        case commit(result: String, revision: String?)
    }
    public enum Failure: Error { case invalid, conflict, unavailable, busy }

    public let project: String
    public private(set) var notes: [ProjectNote] = []
    public private(set) var revisions: [String: String] = [:]

    public init(project: String) { self.project = project }

    public func visible(to enabled: Set<Agent>, includeReplaced: Bool = false) -> [ProjectNote] {
        notes.filter { item in
            guard let agent = item.agent, enabled.contains(agent) else { return false }
            return includeReplaced || item.replacedBy == nil
        }
    }

    public func draft(for recipient: Agent, enabled: Set<Agent>, sourceIDs: Set<String>) -> [ProjectNote] {
        guard enabled.contains(recipient) else { return [] }
        return visible(to: enabled).filter { $0.recipients.contains(recipient) && sourceIDs.contains($0.sessionID) }
    }

    private static func file(_ path: String, directory: URL) -> URL {
        directory.appendingPathComponent(ReplyReference.hash(path) + ".json")
    }

    private static func read(_ path: String, directory: URL) throws -> Self {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw Failure.invalid }
        let file = file(path, directory: directory)
        guard FileManager.default.fileExists(atPath: directory.path) else { return Self(project: path) }
        let parent = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard parent.isDirectory == true, parent.isSymbolicLink != true else { throw Failure.unavailable }
        guard FileManager.default.fileExists(atPath: file.path) else { return Self(project: path) }
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? .max) <= 4_194_304 else {
            throw Failure.unavailable
        }
        let book = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        guard book.project == path, Set(book.notes.map(\.id)).count == book.notes.count,
              book.notes.allSatisfy(\.canSave), book.revisions.values.allSatisfy(validRevision) else { throw Failure.invalid }
        return book
    }

    private static func validRevision(_ value: String) -> Bool {
        [40, 64].contains(value.utf8.count) && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func directory(_ root: URL?) -> URL {
        (root ?? SessionLinks.supportDirectory).appendingPathComponent("ProjectMemory", isDirectory: true)
    }

    public static func load(project: String, root: URL? = nil) throws -> Self {
        try read(project, directory: directory(root))
    }

    public func applying(_ change: Change, at now: Date = .now) throws -> Self {
        var copy = self
        switch change {
        case .save(var note, let previous):
            guard note.canSave, note.replacedBy == nil, previous != note.id else { throw Failure.invalid }
            if let original = notes.first(where: { $0.id == note.id }) {
                guard original.replacedBy == nil, original.sessionID == note.sessionID,
                      original.address == note.address else { throw Failure.invalid }
            }
            if let previous {
                guard let index = notes.firstIndex(where: { $0.id == previous && $0.replacedBy == nil }),
                      notes[index].kind == .decision, note.kind == .decision else { throw Failure.invalid }
                copy.notes[index].replacedBy = note.id
                copy.notes[index].recipients.removeAll()
            }
            note.text = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
            note.updated = now
            copy.notes.removeAll { $0.id == note.id }
            copy.notes.insert(note, at: 0)
        case .remove(let id):
            // Deleting a replacement does not silently reinstate an obsolete decision.
            copy.notes.removeAll { $0.id == id }
        case .commit(let result, let revision):
            guard !result.isEmpty, revision.map(Self.validRevision) ?? true else { throw Failure.invalid }
            copy.revisions[result] = revision
        }
        return copy
    }

    public func saving(_ change: Change, root: URL? = nil) throws -> Self {
        let next = try applying(change)
        let directory = Self.directory(root)
        let file = Self.file(project, directory: directory)
        return try SessionLinks.withLock(at: directory, wait: false, busyError: Failure.busy) {
            guard try Self.read(project, directory: directory) == self else { throw Failure.conflict }
            let data = try JSONEncoder().encode(next)
            guard data.count <= 4_194_304 else { throw Failure.unavailable }
            try data.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return next
        }
    }
}

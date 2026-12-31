import Darwin
import Foundation

/// A short-lived key for memory-only reads. Replacing a file with another of
/// the same size and mtime, changing permissions, or committing a WAL invalidates it.
public struct TranscriptVersion: Equatable, Sendable {
    private struct Stamp: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modified, changed: Int
        let modifiedNanos, changedNanos: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = info.st_mtimespec.tv_sec
            modifiedNanos = info.st_mtimespec.tv_nsec
            changed = info.st_ctimespec.tv_sec
            changedNanos = info.st_ctimespec.tv_nsec
        }
    }

    private let path: String
    private let file: Stamp
    private let wal: Stamp?
    private let created: Date?
    private let project: String?
    private let parent: String?
    var lastWrite: Date {
        Date(timeIntervalSince1970: TimeInterval(max(file.modified, wal?.modified ?? 0)) + 1)
    }

    public init?(_ session: Session) {
        let sqlite = session.agent == .antigravity
        path = sqlite ? session.sourceFile.resolvingSymlinksInPath().path : session.sourceFile.path
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, access(path, R_OK) == 0 else { return nil }
        file = Stamp(info)
        created = session.created
        project = session.projectID
        parent = sqlite && session.isChild ? session.parentSessionID : nil
        if sqlite {
            guard stat(path + "-journal", &info) != 0, errno == ENOENT else { return nil }
            if stat(path + "-wal", &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFREG, access(path + "-wal", R_OK) == 0 else { return nil }
                wal = Stamp(info)
                return
            }
            guard errno == ENOENT else { return nil }
        }
        wal = nil
    }
}


/// A decoded transcript lives only as long as the window's memory cache.
/// Check the file itself, not just the timestamp reported by a session index.
public struct TranscriptSnapshot: Sendable {
    public let messages: [Message]
    public let activity: TranscriptActivity?
    public let replySettings: RecordedReplySettings
    public let sourceFile: URL
    public let byteCost: Int
    private let sessionID: String
    private let version: TranscriptVersion?

    /// Two reads are interchangeable only when both finished on a stable
    /// revision. A missing version must always refresh the reader.
    public func isSameRevision(as other: Self) -> Bool {
        (activity == nil) == (other.activity == nil) && version != nil && version == other.version
            && sessionID == other.sessionID && sourceFile == other.sourceFile
    }

    public static func load(_ session: Session, cached: Self? = nil, includeActivity: Bool = false) throws -> Self {
        let start = TranscriptVersion(session)
        if let start, let cached, cached.sessionID == session.id, cached.sourceFile == session.sourceFile,
           cached.version == start, (cached.activity != nil) == includeActivity {
            return cached
        }
        let messages: [Message], settings: RecordedReplySettings, activity: TranscriptActivity?
        switch session.agent {
        case .codex:
            let reader = includeActivity ? CodexActivityReader() : nil
            let transcript = try CodexSource.transcript(in: session, turn: nil, answer: nil, includeSettings: true,
                                                        activity: reader)
            activity = reader?.finish()
            (messages, settings) = (transcript.messages, transcript.settings)
        case .antigravity:
            let transcript = try AntigravitySource.transcript(in: session, includeSettings: true, includeAssignments: true,
                                                              includeActivity: includeActivity)
            activity = includeActivity ? TranscriptActivity(replyModels: transcript.replyModels, messages: transcript.messages) : nil
            (messages, settings) = (transcript.messages, transcript.settings)
        }
        let stable = start != nil && start == TranscriptVersion(session)
        let cost = messages.reduce(messages.count * MemoryLayout<Message>.stride + (activity?.byteCost ?? 0)) { $0 + $1.storageBytes }
        return Self(messages: messages, activity: activity, replySettings: settings, sourceFile: session.sourceFile, byteCost: cost,
                    sessionID: session.id, version: stable ? start : nil)
    }
}

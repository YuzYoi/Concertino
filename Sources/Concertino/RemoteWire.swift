import Foundation

@MainActor protocol RemoteDesignNotifications: AnyObject {
    var onDesignChange: (@MainActor () -> Void)? { get set }
}

// The protocol names only opaque handles supplied by this Mac. No remote file
// names, arbitrary shell commands, account IDs or client tools are accepted.
enum RemoteQuery: Codable, Equatable, Sendable {
    case library
    case watchDesign
    case updateDesign(from: RemoteDesign, to: RemoteDesign)
    case setMotif(room: String, member: String?, from: Int, to: Int)
    case open(room: String, before: String?, known: String?)
    case send(room: String, id: UUID, text: String)
    case review(room: String, proposal: String)
    case confirm(room: String, id: UUID, ticket: UUID)
    case status(id: UUID)
    case stop(room: String, id: UUID)
}

enum RemoteReply: Codable, Equatable, Sendable {
    case library(RemoteLibrary)
    case design(RemoteDesign)
    case page(RemotePage)
    case unchanged
    case review(RemoteReview)
    case turn(RemoteTurn)
    case error(RemoteProblem)
}

enum RemoteProblem: String, Codable, Error, Sendable {
    case locked, notFound, stale, offline, busy, tooLong, failed, invalid, noMember, readOnly, interrupted, unknown, limited
}

/// Only typed appearance values cross the link. Both apps carry their own vector artwork.
struct RemoteDesign: Codable, Equatable, Sendable {
    enum Appearance: String, Codable, CaseIterable, Sendable { case light, dark, system }
    enum Theme: String, Codable, CaseIterable, Sendable { case music, mystery }
    enum Chart: String, Codable, CaseIterable, Sendable { case score, grid }

    var appearance: Appearance
    var theme: Theme
    var colored: Bool
    var chart: Chart
    var combined: Int
    var codex: Int
    var antigravity: Int
    var ivory: Bool? = nil
    var coloredAvatars: Bool? = nil

    /// Apply only edits made since the last snapshot. An identical concurrent
    /// edit is already satisfied. A conflicting edit leaves all fields alone.
    func merging(_ requested: Self, from base: Self) throws -> Self {
        // Legacy clients omit settings on both sides. A write cannot
        // create a capability or remove a setting it does not understand.
        for path in [\Self.ivory, \Self.coloredAvatars] {
            let known = base[keyPath: path] != nil
            guard known == (requested[keyPath: path] != nil),
                  !known || self[keyPath: path] != nil else { throw RemoteProblem.invalid }
        }
        for value in [base, requested] {
            guard [value.combined, value.codex, value.antigravity].allSatisfy({ (0...0xFFFFFF).contains($0) })
            else { throw RemoteProblem.invalid }
        }
        var result = self
        func merge<T: Equatable>(_ key: WritableKeyPath<Self, T>) throws {
            let old = base[keyPath: key], next = requested[keyPath: key]
            guard old != next else { return }
            guard self[keyPath: key] == old || self[keyPath: key] == next else { throw RemoteProblem.stale }
            result[keyPath: key] = next
        }
        try merge(\.appearance)
        try merge(\.theme)
        try merge(\.colored)
        try merge(\.chart)
        try merge(\.combined)
        try merge(\.codex)
        try merge(\.antigravity)
        try merge(\.ivory)
        try merge(\.coloredAvatars)
        return result
    }
}

struct RemoteLibrary: Codable, Equatable, Sendable {
    let canSend: Bool
    let spaces: [Space]
    var theme: Theme? = nil
    var colorAgentIcons: Bool? = nil
    var design: RemoteDesign? = nil

    enum Theme: String, Codable, Sendable {
        case music, mystery, classic

        init(from decoder: Decoder) throws {
            let name = try decoder.singleValueContainer().decode(String.self)
            self = Self(rawValue: name) ?? .music
        }
    }

    struct Space: Codable, Equatable, Sendable, Identifiable {
        let id: String
        let title: String
        let group: Bool
        let rooms: [RemoteRoom]
    }
}

struct RemoteRoom: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable { case codex, antigravity, group }
    let id: String
    let title: String
    let kind: Kind
    let updated: Date?
    let writable: Bool
    let newChat: Bool
    var preview: String? = nil
    var active: Bool? = nil
    var needsReview: Bool? = nil
    var isMain: Bool? = nil
    var motif: Int? = nil
}

struct RemotePage: Codable, Equatable, Sendable {
    let version: String
    let messages: [Line]
    let older: String?
    let members: [String]
    let active: Bool
    var participants: [Participant]? = nil
    var groupMotif: Int? = nil
    // Identifies the visible conversation and its audience, independent of artwork.
    var contentVersion: String? = nil
    struct Participant: Codable, Equatable, Sendable {
        let name: String
        let motif: Int?
        let agent: String
        var avatarKey: String? = nil
    }
    struct Line: Codable, Equatable, Sendable, Identifiable {
        let id: String
        let name: String
        let fromMe: Bool
        let text: String
        let date: Date?
        let proposal: Bool
        var motif: Int? = nil
        var avatarKey: String? = nil
    }
}

struct RemoteReview: Codable, Equatable, Sendable {
    let ticket: UUID
    let tasks: [Item]
    struct Item: Codable, Equatable, Sendable {
        let recipient: String
        let agent: String
        let task: String
        var summary: String? = nil
        var motif: Int? = nil
        var avatarKey: String? = nil
    }
}

struct RemoteTurn: Codable, Equatable, Sendable, Identifiable {
    enum State: String, Codable, Sendable { case running, completed, stopped, failed, interrupted }
    let id: UUID
    let room: String
    let state: State
    let reply: String?
    let problem: RemoteProblem?
    let canStop: Bool
}

enum RemoteWire {
    // One opt-in, one invalidation. Never a JSON reply, heartbeat, or task.
    static let designChanged = Data([4])
    static let maximumBytes = 512 * 1024
    static let inputLimit = 32 * 1024
    private struct Frame<Value: Codable>: Codable {
        let version: Int
        let body: Value
    }
    static func encode<T: Codable>(_ value: T) throws -> Data {
        let data = try JSONEncoder().encode(Frame(version: 1, body: value))
        guard data.count <= maximumBytes else { throw RemoteProblem.tooLong }
        return data
    }
    static func decode<T: Codable>(_ type: T.Type, from data: Data) throws -> T {
        guard data.count <= maximumBytes else { throw RemoteProblem.tooLong }
        let frame = try JSONDecoder().decode(Frame<T>.self, from: data)
        guard frame.version == 1 else { throw RemoteProblem.invalid }
        return frame.body
    }
}

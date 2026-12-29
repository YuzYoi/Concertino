import Foundation

// The protocol names only opaque handles supplied by this Mac. No remote file
// names, arbitrary shell commands, account IDs or client tools are accepted.
enum RemoteQuery: Codable, Equatable, Sendable {
    case library
    case open(room: String, before: String?, known: String?)
    case send(room: String, id: UUID, text: String)
    case review(room: String, proposal: String)
    case confirm(room: String, id: UUID, ticket: UUID)
    case status(id: UUID)
    case stop(room: String, id: UUID)
}

enum RemoteReply: Codable, Equatable, Sendable {
    case library(RemoteLibrary)
    case page(RemotePage)
    case unchanged
    case review(RemoteReview)
    case turn(RemoteTurn)
    case error(RemoteProblem)
}

enum RemoteProblem: String, Codable, Error, Sendable {
    case locked, notFound, stale, offline, busy, tooLong, failed, invalid, noMember, readOnly, interrupted, unknown, limited
}

struct RemoteLibrary: Codable, Equatable, Sendable {
    let canSend: Bool
    let spaces: [Space]
    var theme: Theme? = nil
    var colorAgentIcons: Bool? = nil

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
    struct Participant: Codable, Equatable, Sendable {
        let name: String
        let motif: Int?
        let agent: String
    }
    struct Line: Codable, Equatable, Sendable, Identifiable {
        let id: String
        let name: String
        let fromMe: Bool
        let text: String
        let date: Date?
        let proposal: Bool
        var motif: Int? = nil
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

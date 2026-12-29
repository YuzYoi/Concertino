import ConcertinoCore
import Foundation

/// Only an opaque room, device, request and outcome are written to disk.
/// Reserve the request before dispatch. An unfinished reservation after
/// relaunch is deliberately not permission to send the same turn again.
@MainActor
final class RemoteReceipts {
    private struct Record: Codable {
        let device: UUID
        let turn: RemoteTurn
    }
    private struct Active {
        let record: Record
        var job: Task<Void, Never>?
    }
    private let journal: GroupArchive
    private var active: [UUID: Active] = [:]
    private var recent: [UUID: Record] = [:]
    private var order: [UUID] = []

    init(file: URL?) { journal = GroupArchive(file: file, exclusive: true) }

    func reset(device: UUID? = nil) {
        for (id, work) in active where device == nil || work.record.device == device {
            active.removeValue(forKey: id)?.job?.cancel()
        }
        recent = recent.filter { device != nil && $0.value.device != device }
        order.removeAll { recent[$0] == nil }
    }

    private func cached(_ id: UUID) -> Record? { active[id]?.record ?? recent[id] }

    func lookup(_ id: UUID, device: UUID) async throws -> RemoteTurn? {
        if let entry = cached(id) {
            guard entry.device == device else { throw RemoteProblem.unknown }
            return entry.turn
        }
        let data = try await journal.header(for: id)
        if let entry = cached(id) {
            guard entry.device == device else { throw RemoteProblem.unknown }
            return entry.turn
        }
        guard let data else { return nil }
        let record = try JSONDecoder().decode(Record.self, from: data)
        guard record.device == device, record.turn.id == id else { throw RemoteProblem.unknown }
        if record.turn.state == .running {
            return .init(id: id, room: record.turn.room, state: .interrupted, reply: nil,
                         problem: .interrupted, canStop: false)
        }
        return record.turn
    }

    func launch(_ id: UUID, device: UUID, room: String, canStop: Bool,
                authorized: @escaping @MainActor () -> Bool,
                operation: @escaping @MainActor () async throws -> RemoteTurn) async throws -> RemoteTurn {
        guard authorized() else { throw RemoteProblem.readOnly }
        if let saved = try await lookup(id, device: device) { return saved }
        guard authorized() else { throw RemoteProblem.readOnly }
        guard active.count < 16, !active.values.contains(where: { $0.record.turn.room == room }) else {
            throw RemoteProblem.busy
        }
        let running = RemoteTurn(id: id, room: room, state: .running, reply: nil, problem: nil, canStop: canStop)
        let reservation = Record(device: device, turn: running)
        active[id] = Active(record: reservation)
        do {
            _ = try await journal.commit(id: id, expectedRevision: 0,
                                         header: JSONEncoder().encode(reservation), entries: [])
        } catch {
            active[id] = nil
            throw RemoteProblem.interrupted
        }
        guard active[id] != nil, authorized() else {
            active[id] = nil
            throw RemoteProblem.interrupted
        }
        // Independent of the socket lifetime. A phone may leave Wi-Fi after
        // tapping Send and should only need to ask for its receipt again.
        active[id]?.job = Task { [weak self] in
            let result: RemoteTurn
            do {
                guard !Task.isCancelled, authorized() else { throw RemoteProblem.interrupted }
                result = try await operation()
            } catch {
                let issue = (error as? RemoteProblem) ?? (error is CancellationError ? .interrupted : .failed)
                result = RemoteTurn(id: id, room: room, state: issue == .interrupted ? .interrupted : .failed,
                                    reply: nil, problem: issue, canStop: false)
            }
            guard let self, active[id] != nil, result.id == id else { return }
            let compact = RemoteTurn(id: id, room: result.room, state: result.state,
                                     reply: nil, problem: result.problem, canStop: false)
            let durable = Record(device: device, turn: compact)
            // On a failed final commit the earlier reservation still blocks retries.
            _ = try? await journal.commit(id: id, expectedRevision: 1, header: JSONEncoder().encode(durable), entries: [])
            guard active.removeValue(forKey: id) != nil, authorized() else { return }
            // Group membership can change while a phone is offline. Only a fresh
            // page lookup checks which messages are still visible to that group.
            let fits = !room.hasPrefix("g") && (try? RemoteWire.encode(RemoteReply.turn(result))) != nil
            recent[id] = fits ? Record(device: device, turn: result) : durable
            order.append(id)
            if order.count > 12 { recent[order.removeFirst()] = nil }
        }
        return running
    }
}

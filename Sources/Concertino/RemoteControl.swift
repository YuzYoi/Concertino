import Combine
import Foundation

/// One Mac-side authority serves the foreground and menu-bar modes. Session
/// handles, cursors and approvals never move between paired devices.
@MainActor
final class RemoteControl {
    @MainActor private final class Workspace {
        let groups = RemoteGroups()
        let sessions = RemoteSessions()
        var pending: (room: String, ticket: UUID, plan: GroupPlan, expires: ContinuousClock.Instant)?

        func reset() {
            pending = nil
            groups.reset()
            sessions.reset()
        }
    }

    let host: RemoteHost
    private let receipts: RemoteReceipts
    private var workspaces: [UUID: Workspace] = [:]
    private var roster: AnyCancellable?
    private var designUpdates: AnyCancellable?

    init(file: URL?, host: RemoteHost? = nil) {
        self.host = host ?? RemoteHost()
        receipts = RemoteReceipts(file: file)
    }

    func start(in store: AppStore) {
        guard roster == nil else { return }
        host.onRequest = { [weak self, weak store] device, data in
            guard let self, let store else { return Data() }
            return await self.respond(device, data, in: store)
        }
        // Downgrades cancel any remaining steps even if write access is
        // restored before the next client reply.
        var writers = Set<UUID>()
        roster = host.$peers.sink { [weak self] peers in
            guard let self else { return }
            let current = Set(peers.map(\.id))
            let allowed = Set(peers.filter(\.canSend).map(\.id))
            let downgraded = writers.subtracting(allowed)
            writers = allowed
            for device in workspaces.keys where !current.contains(device) || downgraded.contains(device) {
                invalidate(device)
            }
        }
        host.onRevoked = { [weak self] device in self?.invalidate(device) }
        host.start()
    }

    private func invalidate(_ device: UUID) {
        workspaces.removeValue(forKey: device)?.reset()
        receipts.reset(device: device)
    }

    func reset() {
        for id in Array(workspaces.keys) { invalidate(id) }
    }

    func stop() {
        roster = nil
        designUpdates = nil
        host.onRequest = nil
        host.onRevoked = nil
        reset()
        host.stop()
    }

    private func respond(_ device: UUID, _ data: Data, in store: AppStore) async -> Data {
        let reply: RemoteReply
        let generation = store.sourceGeneration
        do {
            guard data.count <= RemoteWire.maximumBytes,
                  let query = try? RemoteWire.decode(RemoteQuery.self, from: data) else { throw RemoteProblem.invalid }
            reply = try await answer(query, device: device, store: store)
        } catch {
            reply = .error(error as? RemoteProblem ?? .failed)
        }
        guard generation == store.sourceGeneration, host.peers.contains(where: { $0.id == device }) else {
            return (try? RemoteWire.encode(RemoteReply.error(.locked))) ?? Data()
        }
        return (try? RemoteWire.encode(reply)) ?? (try? RemoteWire.encode(RemoteReply.error(.tooLong))) ?? Data()
    }

    private func answer(_ query: RemoteQuery, device: UUID, store: AppStore) async throws -> RemoteReply {
        guard let peer = host.peers.first(where: { $0.id == device }), !store.ensemble.quitting else {
            throw RemoteProblem.locked
        }
        let workspace = workspaces[device] ?? Workspace()
        workspaces[device] = workspace
        let generation = store.sourceGeneration
        let authorized: @MainActor () -> Bool = { [weak self, weak workspace, weak store] in
            guard let self, let store, let workspace else { return false }
            return self.workspaces[device] === workspace && store.sourceGeneration == generation &&
                !store.ensemble.quitting && self.host.peers.contains { $0.id == device && $0.canSend }
        }
        if case let .status(id) = query {
            guard let receipt = try await receipts.lookup(id, device: device) else { throw RemoteProblem.unknown }
            return .turn(receipt)
        }
        guard store.ready else { throw RemoteProblem.busy }
        let groups = workspace.groups, sessions = workspace.sessions
        switch query {
        case .watchDesign:
            if designUpdates == nil {
                designUpdates = store.designChanges
                    .prefix(untilOutputFrom: host.$online.filter(\.isEmpty))
                    .sink(receiveCompletion: { [weak self] _ in self?.designUpdates = nil },
                          receiveValue: { [weak host] value in host?.designChanged(to: value) })
            }
            let design = store.remoteDesign
            host.noteDesign(design, for: device, subscribe: true)
            return .design(design)
        case .library:
            if !store.groups.ready && store.groups.issue == nil { await store.groups.load() }
            guard !Task.isCancelled, workspaces[device] === workspace, generation == store.sourceGeneration else {
                throw RemoteProblem.stale
            }
            let native = await sessions.spaces(in: store)
            guard !Task.isCancelled, workspaces[device] === workspace, generation == store.sourceGeneration,
                  store.ready, !store.ensemble.quitting, let current = host.peers.first(where: { $0.id == peer.id }) else {
                throw RemoteProblem.stale
            }
            let design = store.remoteDesign
            host.noteDesign(design, for: device)
            return .library(RemoteLibrary(canSend: current.canSend, spaces: groups.spaces(in: store) + native,
                                          theme: design.theme == .music ? .music : .mystery,
                                          colorAgentIcons: design.colored, design: design))
        case .open(let id, let before, let known):
            guard id.utf8.count <= 128, (before?.utf8.count ?? 0) <= 256, (known?.utf8.count ?? 0) <= 256 else {
                throw RemoteProblem.invalid
            }
            if id.hasPrefix("g") { return try await groups.page(id, before: before, known: known, store: store) }
            return try await sessions.page(id, before: before, known: known, store: store)
        default: break
        }
        guard authorized() else { throw RemoteProblem.readOnly }
        func review(_ room: String, text: String? = nil, proposal: String? = nil) async throws -> RemoteReply {
            workspace.pending = nil
            let (preview, plan) = try await groups.prepare(room: room, text: text, proposal: proposal, store: store)
            guard authorized() else { throw RemoteProblem.readOnly }
            workspace.pending = (room, preview.ticket, plan, .now.advanced(by: .seconds(600)))
            return .review(preview)
        }
        switch query {
        case let .setMotif(room, member, from, to):
            return await groups.changeMotif(room: room, member: member, from: from, to: to,
                                            store: store, authorized: authorized)
        case let .updateDesign(base, proposal):
            let saved = try store.applyDesign(proposal, from: base)
            host.noteDesign(saved, for: device)
            return .design(saved)
        case let .send(room, id, text):
            guard room.utf8.count <= 128, !text.isEmpty else { throw RemoteProblem.invalid }
            guard text.utf8.count <= RemoteWire.inputLimit else { throw RemoteProblem.tooLong }
            if room.hasPrefix("g") { return try await review(room, text: text) }
            guard room.hasPrefix("s"), ConversationOutbox.validMessage(text) else { throw RemoteProblem.invalid }
            return .turn(try await receipts.launch(id, device: device, room: room, canStop: false, authorized: authorized) {
                try await sessions.send(text, room: room, id: id, store: store, authorized: authorized)
            })
        case let .review(room, proposal):
            guard room.utf8.count <= 128, proposal.utf8.count <= 128 else { throw RemoteProblem.invalid }
            return try await review(room, proposal: proposal)
        case let .confirm(room, id, ticket):
            guard let pending = workspace.pending, pending.room == room, pending.ticket == ticket,
                  pending.expires > .now else { throw RemoteProblem.stale }
            workspace.pending = nil
            return .turn(try await receipts.launch(id, device: device, room: room, canStop: true, authorized: authorized) {
                try await groups.run(pending.plan, room: room, id: id, store: store, authorized: authorized)
            })
        case let .stop(room, id):
            guard let receipt = try await receipts.lookup(id, device: device), receipt.room == room,
                  receipt.canStop, receipt.state == .running, authorized() else { throw RemoteProblem.stale }
            try groups.stop(room: room, id: id, store: store)
            return .turn(receipt)
        default: throw RemoteProblem.invalid
        }
    }
}

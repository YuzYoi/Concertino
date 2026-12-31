import ConcertinoCore
import Foundation

/// An empty, single-use Antigravity process. Until the post is committed
/// and its queue slot admitted this object has no path to a draft, history
/// or lookup. A cancelled launch must exit before a replacement starts.
@MainActor final class GroupHostPreparation {
    typealias WaitForPost = @Sendable () async throws -> Void
    typealias Launch = @Sendable (GroupHost, @escaping WaitForPost, @escaping GroupShelf.PrepareHostInput,
                                 @escaping GroupHostLookup) async throws -> String
    let key: GroupDraftKey
    let host: GroupHost
    let generation: Int
    private let deadline: ContinuousClock.Instant
    private var client: Task<String, Error>?
    private var expiration: Task<Void, Never>?
    private var waiting: CheckedContinuation<Void, Error>?
    private var admitted: (input: GroupShelf.PrepareHostInput, lookup: GroupHostLookup)?
    private var requested = false

    nonisolated static let connect: Launch = { host, wait, input, lookup in
        let port = SystemProxy.quotaPort()
        return try await AntigravityGroupHost.reply(prompt: input, model: host.model, effort: host.effort,
                                                    schema: GroupArrangement.hostSchema, localProxyPort: port,
                                                    waitForPost: {
            try await wait()
            try Task.checkCancellation()
            guard SystemProxy.quotaPort() == port else { throw CancellationError() }
        }, lookup: lookup)
    }

    init(key: GroupDraftKey, host: GroupHost, generation: Int, after previous: Task<Void, Never>? = nil,
         limit: Duration = .seconds(AntigravityGroupHost.startupTimeout), launch: @escaping Launch) {
        self.key = key
        self.host = host
        self.generation = generation
        let deadline = ContinuousClock.now.advanced(by: limit)
        self.deadline = deadline
        client = Task { [weak self] in
            await previous?.value
            try Task.checkCancellation()
            guard host.agent == .antigravity, .now < deadline else { throw CancellationError() }
            return try await launch(host, { [weak self] in
                guard let self else { throw CancellationError() }
                try await self.waitForPost()
            }, { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.input()
            }, { [weak self] response in
                guard let self else { throw CancellationError() }
                return try await self.lookup(response)
            })
        }
        expiration = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.discard()
        }
    }

    private func waitForPost() async throws {
        guard !Task.isCancelled, client?.isCancelled == false, waiting == nil, .now < deadline else { throw CancellationError() }
        if admitted == nil {
            try await withCheckedThrowingContinuation { waiting = $0 }
        }
        try Task.checkCancellation()
    }

    private func input() async throws -> String {
        guard let admitted, !requested, !Task.isCancelled, client?.isCancelled == false else { throw CancellationError() }
        requested = true
        return try await admitted.input()
    }

    private func lookup(_ response: String) async throws -> String? {
        guard let admitted, requested, !Task.isCancelled, client?.isCancelled == false else { throw CancellationError() }
        return try await admitted.lookup(response)
    }

    @discardableResult func discard() -> Task<String, Error>? {
        guard admitted == nil else { return nil }
        expiration?.cancel()
        client?.cancel()
        waiting?.resume(throwing: CancellationError())
        waiting = nil
        return client
    }

    func use(prepare: @escaping GroupShelf.PrepareHostInput, lookup: @escaping GroupHostLookup) async throws -> String? {
        guard let client, admitted == nil else { throw CancellationError() }
        if .now >= deadline { discard() }
        expiration?.cancel()
        admitted = (prepare, lookup)
        waiting?.resume()
        waiting = nil
        let result = await withTaskCancellationHandler {
            await client.result
        } onCancel: { client.cancel() }
        admitted = nil
        self.client = nil
        try Task.checkCancellation()
        // A failed empty launch costs time, never a duplicate model request.
        guard requested else { return nil }
        return try result.get()
    }
}

/// A separate, single-use client for an already posted follow-up. It can sign
/// in while its predecessor is answering, but cannot read the conversation
/// until that answer is committed. A discarded client never receives a post.
@MainActor final class GroupHostOpening {
    typealias Reply = Task<String, Error>
    private let open: @MainActor (@escaping GroupShelf.PrepareHostInput) -> Reply
    private let prepare: GroupShelf.PrepareHostInput
    private var client: Reply?
    private var expiresAt: ContinuousClock.Instant?
    private var expiration: Task<Void, Never>?
    private var waiting: CheckedContinuation<Void, Error>?
    private var admitted = false
    private var discarded = false
    private var requested = false

    init(prepare: @escaping GroupShelf.PrepareHostInput,
         open: @escaping @MainActor (@escaping GroupShelf.PrepareHostInput) -> Reply) {
        self.prepare = prepare
        self.open = open
    }

    @discardableResult func begin(limit: Duration = .seconds(8)) -> Bool {
        guard client == nil, !admitted, !discarded else { return false }
        client = open { [self] in
            try await waitForTurn(limit: limit)
            return try await prepare()
        }
        return true
    }

    private func waitForTurn(limit: Duration) async throws {
        guard !requested, !discarded, !Task.isCancelled else { throw CancellationError() }
        requested = true
        guard !admitted else { return }
        // Use the remaining startup budget of this specific Antigravity
        // launch. Other clients retain their own idle limit after sign-in.
        let deadline = AntigravityGroupHost.inputDeadline ?? .now.advanced(by: limit)
        expiresAt = deadline
        expiration = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.discard()
        }
        try await withCheckedThrowingContinuation { waiting = $0 }
        try Task.checkCancellation()
    }

    @discardableResult func discard() -> Reply? {
        guard !admitted, let client else { return nil }
        discarded = true
        expiration?.cancel()
        client.cancel()
        waiting?.resume(throwing: CancellationError())
        waiting = nil
        return client
    }

    func start() -> Reply {
        // The timer may still be awaiting the main actor after its deadline.
        if let expiresAt, .now >= expiresAt { discard() }
        admitted = true
        expiration?.cancel()
        guard let client else { return open(prepare) }
        if !discarded {
            waiting?.resume()
            waiting = nil
        }
        return Task {
            let result = await withTaskCancellationHandler {
                await client.result
            } onCancel: { client.cancel() }
            try Task.checkCancellation()
            // The speculative login can fail while its predecessor is still
            // using the native client. Give this post its own checked login
            // on admission, only if the first client never requested input.
            if !discarded {
                guard !requested, !client.isCancelled, case .failure(let error) = result,
                      error is AntigravityGroupHost.LoginCheckFailed else { return try result.get() }
            }
            let fresh = open(prepare)
            return try await withTaskCancellationHandler {
                try await fresh.value
            } onCancel: { fresh.cancel() }
        }
    }
}

/// Register every recipient when the post is journaled. Task scheduling and
/// the order of native replies must never decide which post a session sees first.
@MainActor final class GroupTurnQueue {
    private struct Slot {
        let plan: UUID
        let request: UUID
        enum Lane: Hashable { case session(String), host(UUID, UUID?) }
        let lane: Lane
        var waiting: CheckedContinuation<Bool, Never>?
        var started = false
        var opening: GroupHostOpening?
        var draft: GroupHostPreparation?
        var submittedPosts: Set<UUID>?
        var notify: (() -> Void)?
    }

    private var slots = [Slot]()
    private var exclusive: UUID?
    private var preparing: UUID?
    private var retiring = Set<UUID>()
    private var release: (() -> Void)?

    // While a single batch is already answering in this topic, its input
    // is sealed. Its successor can sign in but must wait for that answer
    // before reading anything. Never jump ahead of another posted turn.
    func canPrepareDraft(host: UUID, topic: UUID?) -> Bool {
        guard preparing == nil, retiring.isEmpty else { return false }
        let sealed = slots.first { $0.lane == .host(host, topic) && $0.started && $0.notify == nil }?.submittedPosts
        return slots.allSatisfy {
            if case .host = $0.lane { return sealed?.contains($0.plan) == true }
            return true
        }
    }

    // A stopped login can outlive the post that started it. Reuse this
    // queue's remaining capacity if the group receives another post.
    func releaseAfterExit(_ action: @escaping () -> Void) {
        if retiring.isEmpty { action() } else { release = action }
    }

    func register(_ plan: GroupPlan, prepared: GroupHostPreparation? = nil) {
        if plan.sequence != nil { exclusive = plan.id }
        if let host = plan.host, let receipt = plan.message.receipts.first {
            slots.append(Slot(plan: plan.id, request: receipt.id, lane: .host(host.id, plan.message.topic), draft: prepared))
            if prepared != nil { preparing = receipt.id }
        }
        for target in plan.targets {
            slots.append(Slot(plan: plan.id, request: target.id, lane: .session(target.member.sessionID)))
        }
    }

    func preparation(for id: UUID) -> GroupHostPreparation? {
        slots.first { $0.request == id && $0.started }?.draft
    }

    func owns(_ session: String, in outbox: ConversationOutbox) -> Bool {
        slots.contains { $0.started && $0.lane == .session(session) && outbox.ownsGroupTurn(session, request: $0.request) }
    }

    func acquire(_ id: UUID, opening: GroupHostOpening? = nil) async -> Bool {
        guard let i = slots.firstIndex(where: { $0.request == id }) else { return false }
        return await withCheckedContinuation { continuation in
            slots[i].opening = opening
            slots[i].waiting = continuation
            advance()
        }
    }

    func submitted(_ id: UUID, posts: [UUID], notify: (() -> Void)? = nil) {
        guard let i = slots.firstIndex(where: { $0.request == id && $0.started }) else { return }
        slots[i].submittedPosts = Set(posts)
        slots[i].notify = notify
        advance()
    }

    func amended(_ id: UUID, posts: [UUID]) {
        guard let i = slots.firstIndex(where: { $0.request == id && $0.started && $0.notify != nil }) else { return }
        slots[i].submittedPosts = Set(posts)
    }

    func finish(_ id: UUID) {
        let slot = slots.first { $0.request == id }
        if let slot { discard(slot) }
        let batch = slot?.submittedPosts ?? []
        let joined = slots.filter { !$0.started && batch.contains($0.plan) }
        slots.removeAll { $0.request == id || batch.contains($0.plan) }
        for slot in joined {
            discard(slot)
            slot.waiting?.resume(returning: false)
        }
        advance()
    }

    func stop(_ plan: UUID) {
        let cancelled = slots.filter { $0.plan == plan && !$0.started }
        slots.removeAll { $0.plan == plan && !$0.started }
        for slot in cancelled {
            discard(slot)
            slot.waiting?.resume(returning: false)
        }
        advance()
    }

    func retire(_ plan: UUID) {
        if exclusive == plan { exclusive = nil }
        stop(plan)
    }

    private func discard(_ slot: Slot) {
        guard preparing == slot.request || slot.started else { return }
        if preparing == slot.request { preparing = nil }
        guard let client = slot.draft?.discard() ?? slot.opening?.discard() else { return }
        let id = slot.request
        retiring.insert(id)
        Task { [self] in
            _ = await client.result
            retiring.remove(id)
            advance()
            if retiring.isEmpty {
                release?()
                release = nil
            }
        }
    }

    private func advance() {
        // A conversation can still be consulted while all four member turns
        // are occupied. It never opens one of their native sessions.
        var remaining = 4
        var hosts = 2 - retiring.count
        for slot in slots where slot.started {
            switch slot.lane {
            case .session: remaining -= 1
            case .host: hosts -= 1
            }
        }
        var seen = Set<Slot.Lane>()
        for i in slots.indices {
            // Even before a later step of a discussion is ready, its place in
            // the original session is reserved. Unrelated sessions can proceed.
            guard seen.insert(slots[i].lane).inserted,
                  let waiting = slots[i].waiting else { continue }
            switch slots[i].lane {
            case .session:
                guard remaining > 0, exclusive == nil || slots[i].plan == exclusive else { continue }
                remaining -= 1
            case .host:
                guard hosts > 0, !retiring.contains(slots[i].request) else { continue }
                if preparing == slots[i].request {
                    preparing = nil
                } else if hosts == 1, let preparing,
                          let index = slots.firstIndex(where: { $0.request == preparing }) {
                    // A ready conversation takes priority. Keep both the
                    // client and its lane occupied until cancellation settles.
                    discard(slots[index])
                    slots[index].draft = nil
                    hosts -= 1
                    continue
                }
                hosts -= 1
            }
            slots[i].started = true
            slots[i].waiting = nil
            waiting.resume(returning: true)
        }
        // A client that can accept a correction mid-turn needs no second
        // process. This only signals availability. The journal decides which
        // adjacent messages are eligible, and whether they are still allowed.
        for slot in slots where slot.notify != nil {
            if let included = slot.submittedPosts, slots.contains(where: {
                $0.lane == slot.lane && !included.contains($0.plan) && $0.waiting != nil
            }) { slot.notify?() }
        }
        // Prefer an independent conversation to an early sign-in. Only the
        // first post outside the sealed batch may use the second host slot.
        guard hosts == 1, preparing == nil,
              let current = slots.first(where: { $0.submittedPosts != nil && $0.notify == nil }),
              let included = current.submittedPosts,
              let next = slots.first(where: { $0.lane == current.lane && !included.contains($0.plan) }),
              !retiring.contains(next.request), let opening = next.opening else { return }
        if opening.begin() { preparing = next.request }
    }
}

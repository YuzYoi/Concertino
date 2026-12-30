import ConcertinoCore
import Foundation

@MainActor enum GroupQuota {
    static func knownBlocked(_ session: Session, store: AppStore,
                             options: ReplyOptions = .init(), modelTitle: String? = nil) -> Bool {
        decision(session, store: store, options: options, modelTitle: modelTitle) ?? false
    }

    static func blocked(_ session: Session, store: AppStore,
                        options: ReplyOptions = .init(), modelTitle: String? = nil) async -> Bool {
        if let result = decision(session, store: store, options: options, modelTitle: modelTitle) { return result }
        // Only differing Antigravity pools need a local lookup. Recheck the
        // live readings after suspension, including any intervening reset.
        let reply = await Task.detached(priority: .userInitiated) {
            session.lastAntigravityReplySettings()
        }.value
        return decision(session, store: store, model: reply?.model, title: reply?.title) ?? false
    }

    private static func decision(_ session: Session, store: AppStore, options: ReplyOptions, modelTitle: String?) -> Bool? {
        // An explicit selection replaces the previous model, even when its ID is opaque.
        if let model = options.model {
            let title = families(model).isEmpty ? modelTitle : nil
            return decision(session, store: store, model: model, title: title) ?? false
        }
        return decision(session, store: store, model: session.recordedReply.model, title: session.recordedReply.title)
    }

    private static func families(_ name: String) -> Set<Substring> {
        Set(name.lowercased().split { !$0.isLetter }).intersection(["gemini", "claude", "gpt"])
    }

    static func exhausted(_ quota: Quota, at now: Date) -> Bool {
        guard quota.minutes == 300 || quota.minutes == 10_080, quota.usedPercent == 100,
              (0...180).contains(now.timeIntervalSince(quota.observed)),
              let reset = quota.resets, reset > now else { return false }
        return reset.timeIntervalSince(quota.observed) <= Double(quota.minutes * 60)
    }

    /// A missing model is inconclusive unless both pools agree. Subscription
    /// labels and estimates are independent of a measured zero balance.
    private static func decision(_ session: Session, store: AppStore, model: String?, title: String?) -> Bool? {
        decision(for: session.agent, store: store, model: model, title: title)
    }

    static func decision(for agent: Agent, store: AppStore, model: String?, title: String? = nil) -> Bool? {
        guard !store.usesCachedQuota(for: agent) else { return false }
        let now = Date()
        let primary = store.readings(for: agent, at: now).contains { exhausted($0, at: now) }
        guard agent == .antigravity else { return primary }
        let secondary = store.claudeMenuQuotas.first {
            ($0.group == "Claude" || $0.group == "Claude + GPT") && exhausted($0, at: now)
        }
        let matches = families([model, title].compactMap { $0 }.joined(separator: " "))
        if matches.count == 1 {
            switch matches.first {
            case "gemini": return primary
            case "claude": return secondary != nil
            case "gpt": return secondary?.group == "Claude + GPT"
            default: break
            }
        }
        return primary == (secondary != nil) ? primary : nil
    }
}

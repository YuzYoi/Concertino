import Foundation

extension Quota {
    public static func isGeminiGroup(_ name: String) -> Bool {
        let group = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return group == "gemini" || group == "gemini models"
    }

    public static func savedAntigravityReadings(in defaults: UserDefaults) -> [Quota] {
        func saved(_ key: String) -> [Quota]? {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Quota].self, from: $0) }
        }
        // The desktop snapshot superseded the CLI snapshot, including an explicitly empty report.
        let lastSnapshot = saved("antigravityDesktopQuota") ?? saved("antigravityCLIQuota") ?? []
        return (saved("antigravityQuota") ?? []) + lastSnapshot
    }

    public func hasEnded(at date: Date) -> Bool {
        (resets ?? observed.addingTimeInterval(Double(minutes) * 60)) <= date
    }
}

// Optional provider readings recorded by CodexBar. Installation is not required.
// Keep model windows and accounts separate, and preserve the original observation time.
enum QuotaHistory {
    private struct History: Decodable {
        let accounts: [String: [Window]]?
        let preferredAccountKey: String?
        let unscoped: [Window]?
    }
    private struct Window: Decodable {
        let name: String?
        let windowMinutes: Int?
        let entries: [Observation]
    }
    private struct Observation: Decodable {
        let capturedAt: String
        let resetsAt: String?
        let usedPercent: Double
    }

    static func read(_ url: URL, through now: Date) -> [Quota] {
        guard let data = try? Data(contentsOf: url), let history = try? JSONDecoder().decode(History.self, from: data) else { return [] }
        let windows: [Window]
        if let key = history.preferredAccountKey, let selected = history.accounts?[key] { windows = selected }
        else if let accounts = history.accounts, accounts.count == 1, let only = accounts.values.first { windows = only }
        else { windows = history.unscoped ?? [] }
        let fractional = ISO8601DateFormatter(), whole = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func date(_ value: String) -> Date? { fractional.date(from: value) ?? whole.date(from: value) }
        return windows.compactMap { window in
            guard let minutes = window.windowMinutes, [300, 10080].contains(minutes) else { return nil }
            var best: (entry: Observation, at: Date)?
            for entry in window.entries where (0...100).contains(entry.usedPercent) {
                guard let at = date(entry.capturedAt), at <= now else { continue }
                if best == nil || at > best!.at { best = (entry, at) }
            }
            guard let best else { return nil }
            return Quota(minutes: minutes, usedPercent: best.entry.usedPercent, resets: best.entry.resetsAt.flatMap(date),
                         observed: best.at, group: window.name ?? "", source: "CodexBar")
        }
    }
}

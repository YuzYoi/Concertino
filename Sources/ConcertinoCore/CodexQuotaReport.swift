import Foundation

public struct CodexQuotaReport: Sendable {
    let observed: Date
    let windows: [Quota]

    private struct Window: Decodable {
        let windowDurationMins: Int?
        let usedPercent: Double
        let resetsAt: Double?
    }

    // The same account type is named planType in the app server and
    // plan_type in local token events. Never surface arbitrary server text.
    static func planName(_ value: Any?) -> String? {
        switch (value as? String)?.lowercased() {
        case "free": "Free"
        case "go": "Go"
        case "plus": "Plus"
        case "prolite": "Pro"
        case "pro": "Pro (More)"
        case "promax": "Pro (Max)"
        case "team": "Team"
        case "business", "self_serve_business_prolite", "self_serve_business_usage_based": "Business"
        case "enterprise", "ent26", "enterprise_cbp_automation", "enterprise_cbp_usage_based", "hc_consumption", "law", "finserv": "Enterprise"
        case "edu": "Edu"
        case "edu_plus": "Edu Plus"
        case "edu_pro": "Edu Pro"
        case "sci": "Academic Researchers"
        case "sci_plus": "Academic Researchers Plus"
        default: nil
        }
    }

    public static func fetch(codexHome: URL) -> Self? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let command = CodexAppServer.executable(home: home),
              let server = try? CodexAppServer(command: command, home: home, codexHome: codexHome) else { return nil }
        defer { server.close() }
        do {
            try server.initialize()
            let reply = try server.request("account/rateLimits/read", [:])
            return Self(reply: reply, observed: Date())
        } catch { return nil }
    }

    init?(reply: [String: Any], observed: Date) {
        let buckets = reply["rateLimitsByLimitId"] as? [String: Any]
        guard let raw = (buckets?["codex"] ?? reply["rateLimits"]) as? [String: Any],
              raw["limitId"] == nil || raw["limitId"] is NSNull || raw["limitId"] as? String == "codex" else { return nil }
        let legacy = reply["rateLimits"] as? [String: Any]
        let plan = Self.planName(raw["planType"]) ??
            (legacy?["limitId"] as? String == "codex" ? Self.planName(legacy?["planType"]) : nil)
        let decoder = JSONDecoder()
        let windows = ["primary", "secondary"].compactMap { key -> Quota? in
            guard let fields = raw[key] as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: fields),
                  let window = try? decoder.decode(Window.self, from: data),
                  let minutes = window.windowDurationMins, Quota.validMinutes.contains(minutes),
                  window.resetsAt.map({ $0.isFinite && $0 >= 0 }) ?? true,
                  (0...100).contains(window.usedPercent) else { return nil }
            var quota = Quota(minutes: minutes, usedPercent: window.usedPercent,
                              resets: window.resetsAt.map(Date.init(timeIntervalSince1970:)), observed: observed)
            quota.planName = plan
            return quota
        }
        guard !windows.isEmpty || (raw["primary"] is NSNull && raw["secondary"] is NSNull) else { return nil }
        self.observed = observed
        self.windows = windows
    }

    public func readings(over profile: Profile?) -> [Quota]? {
        guard observed >= (profile?.quotaReportDate ?? .distantPast) else { return nil }
        return windows
    }

    public func apply(to library: inout Library) {
        guard var profile = library.profiles[.codex], let readings = readings(over: profile) else { return }
        profile.quotas = readings
        profile.quotaReportDate = observed
        library.profiles[.codex] = profile
    }
}

import Foundation
import Observation
import ConcertinoCore

/// A closed set of anonymous events. Live site names, addresses, server
/// labels, route names and application identities have no field on disk.
enum NetworkChange: Codable, Sendable, Equatable {
    case sites(SiteCheck.Focus, checks: Int = 1)
    case load(down: Bool, up: Bool)
    case switched, restored, rolledBack
}

struct NetworkMoment: Identifiable, Sendable {
    enum Kind: Sendable {
        case check(NetworkChange)
        case server(name: String, loss: Double?)
    }
    let date: Date
    let kind: Kind
    let id: String

    init(_ change: NetworkChange, at date: Date) {
        kind = .check(change)
        self.date = date
        id = UUID().uuidString
    }

    init(server: String, loss: Double?, at date: Date, id: String) {
        kind = .server(name: server, loss: loss)
        self.date = date
        self.id = id
    }
}

/// One bounded journal shared by the IP and VPN pages. Saving across launches
/// is opt-in and never backfills events that predate the user's choice.
@MainActor @Observable final class NetworkJournal {
    struct Saved: Codable, Sendable {
        let date: Date
        let change: NetworkChange
    }

    // Used only while running to distinguish two sites with the same symptom.
    // The journal on disk has no site or exit identifiers.
    private struct Symptom: Equatable {
        let type: SiteDiagnosis
        let failure: SiteFailure?
        let httpError: Int?
    }
    @ObservationIgnored private var previousRound: [String: Symptom] = [:]

    nonisolated static let key = "network.incidents.v1"
    private static let limit = 48
    private let defaults: UserDefaults?
    private(set) var entries: [NetworkMoment] = []
    private var savedCount = 0
    private(set) var saving = false

    init(defaults: UserDefaults? = nil, now: Date = Date()) {
        self.defaults = defaults
        guard let data = defaults?.data(forKey: Self.key), data.count <= 32_768,
              let records = try? JSONDecoder().decode([Saved].self, from: data) else { return }
        saving = true
        let start = TokenActivity.lastSevenDays(through: now)[0]
        entries = records.suffix(Self.limit).compactMap { item in
            guard item.date >= start, item.date <= now else { return nil }
            if case .sites(let focus, let checks) = item.change {
                guard (1...100).contains(focus.total), (1...focus.total).contains(focus.affected),
                      (1...86_400).contains(checks) else { return nil }
            }
            return NetworkMoment(item.change, at: item.date)
        }
        savedCount = entries.count
        if savedCount != records.count { save() }
    }

    func setSaving(_ enabled: Bool) {
        guard enabled != saving else { return }
        saving = enabled
        previousRound.removeAll()
        savedCount = 0
        if enabled { save() }
        else {
            entries.removeAll()
            defaults?.removeObject(forKey: Self.key)
        }
    }

    func prune(at now: Date = Date()) {
        let start = TokenActivity.lastSevenDays(through: now)[0]
        guard entries.contains(where: { $0.date < start || $0.date > now }) else { return }
        let valid: (NetworkMoment) -> Bool = { $0.date >= start && $0.date <= now }
        savedCount = entries.suffix(savedCount).filter(valid).count
        entries = entries.filter(valid)
        if saving { save() }
    }

    func add(_ change: NetworkChange, at date: Date = Date()) {
        previousRound.removeAll()
        prune(at: date)
        entries = Array(entries.suffix(Self.limit - 1))
        entries.append(NetworkMoment(change, at: date))
        if saving {
            savedCount = min(savedCount + 1, entries.count)
            save()
        }
    }

    func record(_ reports: [String: SiteReport], at date: Date, sameExit: Bool = true) {
        let check = SiteCheck(reports)
        guard let focus = check.focus else { previousRound.removeAll(); return }
        var symptoms: [String: Symptom] = [:]
        for (id, type) in check.issues {
            symptoms[id] = Symptom(type: type, failure: reports[id]?.failure,
                                   httpError: type == .http ? reports[id]?.reading?.status : nil)
        }
        // Repeated checks during a single incident shouldn't fill the Timeline.
        // A successful round, a route change or a consent change breaks the run.
        if sameExit, previousRound == symptoms, let previous = entries.last,
           case .check(.sites(let prior, let count)) = previous.kind, prior == focus,
           Calendar.current.isDate(date, inSameDayAs: previous.date),
           (0...900).contains(date.timeIntervalSince(previous.date)), count < 86_400 {
            entries[entries.count - 1] = NetworkMoment(.sites(focus, checks: count + 1), at: date)
            if saving { save() }
        } else {
            add(.sites(focus), at: date)
        }
        previousRound = symptoms
    }

    private func save() {
        guard let defaults else { return }
        let values = entries.suffix(savedCount).compactMap { item -> Saved? in
            guard case .check(let change) = item.kind else { return nil }
            return Saved(date: item.date, change: change)
        }
        if let data = try? JSONEncoder().encode(values) { defaults.set(data, forKey: Self.key) }
    }
}

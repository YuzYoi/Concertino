import ConcertinoCore
import Foundation

/// The current project is a directory, not a title. A reference identifies the
/// desktop project for a new session. Its history is never used as a prompt.
struct EnsembleProject: Sendable {
    let path: String
    private let byAgent: [Agent: [Session]]

    init(_ project: Project) {
        path = project.path
        let root = project.path
        let eligible = project.sessions.filter {
            $0.roots.contains(root) && $0.supportsOriginalDesktop(in: root)
        }
        // A directory can be re-imported as a new Antigravity project.
        // The picker and the send guard must use the same desktop identity.
        let projectID = eligible.first { $0.agent == .antigravity }?.projectID
        byAgent = Dictionary(grouping: eligible.filter {
            $0.agent != .antigravity || $0.projectID == projectID
        }, by: \.agent)
    }

    func conversations(for agent: Agent) -> [Session] { byAgent[agent] ?? [] }

    func reference(for agent: Agent) -> Session? {
        byAgent[agent]?.first
    }

    var ready: Bool { Agent.allCases.allSatisfy { reference(for: $0) != nil } }
}

struct EnsembleStep: Equatable, Identifiable, Codable, Sendable {
    var id: EnsembleRole { role }
    let role: EnsembleRole
    let after: [EnsembleRole]
    let task: String
}

struct EnsemblePlan: Equatable, Codable, Sendable {
    let summary: String
    let steps: [EnsembleStep]

    static func request(_ goal: String) -> String {
        EnsemblePrompt.plan(goal)
    }

    /// Accept a single, bounded list from the Designer's exact receipt. Reject
    /// ambiguous lists as a whole. No response from another role is executable.
    init(reply: String) throws {
        var header: [String] = [], result: [EnsembleStep] = []
        let invalid = EnsembleIssue("Couldn’t read the task list. No tasks were sent.")
        var seen = Set<EnsembleRole>()
        for raw in reply.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            guard line.hasPrefix("- [") else {
                guard result.isEmpty else { throw invalid }
                header.append(line)
                continue
            }
            guard let end = line.firstIndex(of: "]") else { throw invalid }
            let tag = line[line.index(line.startIndex, offsetBy: 3)..<end].components(separatedBy: " after ")
            guard tag.count <= 2, let role = EnsembleRole(rawValue: tag[0]),
                  role != .designer, !seen.contains(role), !line.utf8.contains(0) else { throw invalid }
            var dependencies: [EnsembleRole] = []
            if tag.count == 2 {
                guard let earlier = EnsembleRole(rawValue: tag[1]), seen.contains(earlier) else { throw invalid }
                dependencies.append(earlier)
            }
            // Quality checks never race the implementation they are checking.
            if role == .qc && seen.contains(.worker) && !dependencies.contains(.worker) {
                dependencies.append(.worker)
            }
            if role == .worker && seen.contains(.qc) { throw invalid }
            let task = line[line.index(after: end)...].trimmingCharacters(in: .whitespaces)
            guard !task.isEmpty, task.utf8.count <= 8_000 else { throw invalid }
            result.append(EnsembleStep(role: role, after: dependencies, task: task))
            seen.insert(role)
        }
        guard !header.isEmpty || !result.isEmpty else { throw invalid }
        summary = header.joined(separator: "\n")
        steps = result
    }

    func ready(_ completed: Set<EnsembleRole>, assignments: [EnsembleRole: Agent]) -> [EnsembleStep] {
        var agents = Set<Agent>()
        return steps.filter { step in
            !completed.contains(step.role) && step.after.allSatisfy(completed.contains) &&
            assignments[step.role].map { agents.insert($0).inserted } == true
        }
    }

    private func evidence(_ results: [EnsembleRole: String], roles: [EnsembleRole],
                          includeTasks: Bool = false) throws -> String {
        let data = try roles.map { role -> [String: String] in
            guard let text = results[role], !text.isEmpty else { throw EnsembleIssue("Check delivery") }
            var row = ["role": role.rawValue, "result": text]
            if includeTasks { row["task"] = steps.first(where: { $0.role == role })?.task }
            return row
        }
        let encoded = try JSONEncoder().encode(data)
        guard encoded.count <= 55_000 else { throw EnsembleIssue("Open the original conversation to check the full reply.") }
        return String(decoding: encoded, as: UTF8.self)
    }

    func request(_ step: EnsembleStep, results: [EnsembleRole: String]) throws -> String {
        try EnsemblePrompt.task(step.task, role: step.role.rawValue, evidence: evidence(results, roles: step.after))
    }

    func finish(_ results: [EnsembleRole: String], takingOver: Bool = false) throws -> String {
        try EnsemblePrompt.finish(evidence(results, roles: steps.map(\.role), includeTasks: takingOver))
    }
}

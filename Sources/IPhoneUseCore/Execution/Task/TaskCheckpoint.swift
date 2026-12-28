import Foundation

/// One bounded handoff, owned by the same session, on one live observation.
struct TaskCheckpoint {
    let ticket = UUID().uuidString
    let observation: String
    let state: TaskReply
    let created = ProcessInfo.processInfo.systemUptime

    init(observation: String, state: TaskReply) throws {
        guard try jsonData(state).count < 52_000 else { throw TaskPlan.invalid }
        self.observation = observation
        self.state = state
    }

    static let expired = IPhoneUseError("task_resume_expired",
        "This decision no longer belongs to the current page. Inspect the latest screen without replaying input.")
}

struct TaskCorrection {
    let ticket: String
    private let changes: [TaskStep]
    private let replacement: TaskReview.Replacement

    init(_ fields: TaskReply) throws {
        guard let ticket = fields["ticket"] as? String, UUID(uuidString: ticket) != nil,
              Set(fields.keys).isSubset(of: ["ticket", "steps", "replace"]),
              let steps = fields["steps"] as? [TaskReply], (1...8).contains(steps.count),
              let choice = (fields["replace"] ?? "first") as? String,
              let replacement = TaskReview.Replacement(rawValue: choice) else { throw TaskPlan.invalid }
        self.ticket = ticket
        self.replacement = replacement
        changes = try steps.enumerated().map { try TaskStep($1, continuous: true, selection: $0 == 0) }
    }

    func applying(to checkpoint: TaskReply) throws -> [TaskStep] {
        guard let remaining = checkpoint["remaining"] as? [TaskReply] else { throw TaskPlan.invalid }
        let keep = try replacement.retained(from: remaining).map { try TaskStep($0, continuous: true) }
        let steps = changes + keep
        guard steps.count <= 16 else { throw TaskPlan.invalid }
        return steps
    }
}

extension ObservationCache {
    func checkpoint(_ state: TaskReply, on id: String) throws -> String {
        guard currentID == id else { throw TaskCheckpoint.expired }
        let value = try TaskCheckpoint(observation: id, state: state)
        taskCheckpoint = value
        return value.ticket
    }

    func resume(_ ticket: String, on id: String) throws -> TaskReply {
        guard let checkpoint = taskCheckpoint, checkpoint.ticket == ticket,
              currentID == id, id == checkpoint.observation else { throw TaskCheckpoint.expired }
        taskCheckpoint = nil
        guard ProcessInfo.processInfo.systemUptime - checkpoint.created <= 180 else { throw TaskCheckpoint.expired }
        return checkpoint.state
    }
}

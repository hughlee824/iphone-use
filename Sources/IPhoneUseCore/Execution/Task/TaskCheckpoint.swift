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
              let steps = fields["steps"] as? [TaskReply], !steps.isEmpty,
              let choice = (fields["replace"] ?? "first") as? String,
              let replacement = TaskReview.Replacement(rawValue: choice) else { throw TaskPlan.invalid }
        self.ticket = ticket
        self.replacement = replacement
        changes = try steps.map { try TaskStep($0, continuous: true) }
    }

    func applying(to checkpoint: TaskReply) throws -> [TaskStep] {
        guard let remaining = checkpoint["remaining"] as? [TaskReply] else { throw TaskPlan.invalid }
        let keep = try replacement.retained(from: remaining).map { try TaskStep($0, continuous: true) }
        return changes + keep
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

extension TaskExecution {
    func suspend(on page: TaskPage) throws -> String {
        try validate(page)
        guard !page.frame.visual, !lastInputUnresolved, plan.provider == .agent,
              let controller else { throw TaskCheckpoint.expired }
        var state: TaskReply = [
            "goal": plan.goal, "display": page.frame.display, "revisions": controller.revisions,
            "completed": completed, "remaining": pending.map(\.value),
            "truncated": memory.truncated, "operations": controller.priorOperations + deviceActions
        ]
        state["bundle"] = scope
        state["submitted"] = submitted
        state["issued"] = controller.issued.sorted()
        var retained = memory.pages
        // Reserve room for the transport envelope. Historical data is text only.
        state["pages"] = retained
        while try jsonData(state).count >= 51_000, retained.count > 1 {
            retained.remove(at: 1)
            state["pages"] = retained
            state["truncated"] = true
        }
        guard try jsonData(state).count < 52_000 else { throw TaskCheckpoint.expired }
        let reply = try request("batch-inspect", ["reference": page.frame.observation, "taskCheckpoint": state])
        guard reply["ok"] as? Bool == true, let ticket = reply["ticket"] as? String, UUID(uuidString: ticket) != nil
        else { throw TaskCheckpoint.expired }
        return ticket
    }

    func restore(_ state: TaskReply, on page: TaskPage) throws {
        let expected = state["bundle"] as? String
        guard expected == page.frame.bundle || page.frame.hasScreen(for: expected),
              state["display"] as? String == page.frame.display,
              let progress = state["completed"] as? [TaskReply], let pages = state["pages"] as? [TaskReply],
              let truncated = state["truncated"] as? Bool else {
            throw TaskCheckpoint.expired
        }
        // The ticket already pins the same live observation. A requested
        // scope can survive handoff even when the image has no AX identity.
        scope = expected ?? scope
        memory.restore(pages, truncated: truncated)
        completed = progress
        submitted = state["submitted"] as? String
    }
}

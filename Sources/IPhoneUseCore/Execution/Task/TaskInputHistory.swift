import Foundation

/// The position in the user's request identifies an input goal. Its text
/// may occur many times, even in the same document.
struct TaskInputGoal {
    enum Purpose: String, CaseIterable {
        case search, refine, filter, open, separate
    }

    let index: Int
    let text: String
    let purpose: Purpose
    let target: String?

    var context: TaskReply {
        var result: TaskReply = ["id": index, "text": text, "purpose": purpose.rawValue]
        result["target"] = target
        return result
    }

    static var schema: TaskReply {
        let fields: TaskReply = [
            "text": ["type": "string"],
            "purpose": ["type": "string", "enum": Purpose.allCases.map(\.rawValue)] as TaskReply,
            "target": ["type": ["string", "null"]]
        ]
        let item: TaskReply = ["type": "object", "additionalProperties": false,
                               "required": fields.keys.sorted(), "properties": fields]
        return ["type": "array", "items": item]
    }

    static func unpack(_ input: inout TaskReply) -> [TaskInputGoal] {
        guard let values = input["queries"] as? [TaskReply] else { return [] }
        let goals = values.enumerated().map { index, value in
            TaskInputGoal(index: index + 1, text: value["text"] as? String ?? "",
                          purpose: Purpose(rawValue: value["purpose"] as? String ?? "") ?? .search,
                          target: TaskPlan.text(value["target"], max: 160))
        }
        input["queries"] = goals.map(\.text)
        return goals
    }
}

/// Non-executable history for one planner thread. No references, coordinates,
/// screen data or old commands can be restored from this history.
struct TaskInputHistory {
    private(set) var goals: [TaskInputGoal] = []
    private var events: [TaskReply] = []
    private var nextDestination: Int?
    private var progress: String?

    mutating func prepare(_ goals: [TaskInputGoal], steps: inout [TaskStep], on opening: TaskPage) {
        self.goals = goals
        nextDestination = nil
        // Only the known part of a declarative route becomes device work.
        // The thread chooses the next independent destination on the landing
        // screen. Never split an explicit list of commands or a local route.
        if let boundary = steps.indices.first(where: { index in
            let step = steps[index]
            guard let goal = step.inputGoal else { return false }
            if goal.index > 1 { return goal.purpose != .refine }
            if goal.purpose == .separate { return true }
            // A draft can own the keyboard while several other bars match.
            // Let the thread choose the destination before generating any edit.
            if index == 0, case .failure = opening.nativeSearch,
               opening.frame.elements.contains(where: { $0.isEditor && $0.focused }),
               opening.preferredEntry(for: step) == nil { return true }
            // A destination can be opened directly in a known bar. On a
            // collection screen an unqualified search can just filter rows.
            // Decide where to go before synthesizing a search transaction.
            return goal.purpose == .open && (index > 0 || opening.preferredEntry(for: step) == nil)
        }) {
            nextDestination = steps[boundary].inputGoal?.index
            steps.removeSubrange(boundary...)
        }
    }

    func goal(_ index: Int?) -> TaskInputGoal? {
        guard let index, index > 0, index <= goals.count else { return nil }
        return goals[index - 1]
    }

    mutating func plan(_ decision: TaskDecision) {
        if decision.outcome != nil { nextDestination = nil }
        if !decision.note.isEmpty { progress = String(decision.note.prefix(512)) }
    }

    mutating func record(_ fields: TaskReply, on frame: TaskFrame, step: TaskStep?, reply: TaskReply) {
        guard let text = fields["text"] as? String else { return }
        let receipt = reply["result"] as? TaskReply ?? [:]
        let active = frame.elements.first { $0.isEditor && $0.focused } ?? frame.searchEcho?.responder
        var event: TaskReply = ["from": frame.observation]
        if text != step?.inputGoal?.text { event["text"] = text }
        event["input"] = step?.inputGoal?.index
        event["mode"] = fields["mode"]
        event["to"] = receipt["afterObservationID"]
        event["outcome"] = reply["outcome"]
        event["transport"] = receipt["transportStatus"]
        event["releaseQueued"] = receipt["keyboardReleaseQueued"]
        event["editor"] = active?.role
        event["label"] = active.map { String($0.label.prefix(120)) }
        event["heading"] = frame.navigationTitles?.first.map { String($0.prefix(120)) }
        if let parent = active?.parent, let group = frame.elements.first(where: { $0.ref == parent }) {
            event["container"] = String(group.label.prefix(120))
        }
        events.append(event)
    }

    func describe(in context: inout TaskReply) {
        if !goals.isEmpty { context["inputGoals"] = goals.map(\.context) }
        if !events.isEmpty { context["inputEvents"] = events }
        context["planNextDestination"] = nextDestination
        context["plannerProgress"] = progress
    }
}

extension TaskController {
    func describeInput(in context: inout TaskReply) {
        inputHistory.describe(in: &context)
        guard inputHistory.goals.isEmpty else { return }
        let remaining = originalQueries.filter { !issued.contains($0) && !bypassedLookups.contains($0) }
        context["remainingQueries"] = remaining
        let entered = remaining.filter { edits[$0] != nil || literalEdit?.query == $0 }
        if !entered.isEmpty { context["enteredQueries"] = entered }
    }
}

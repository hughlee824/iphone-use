import Foundation

/// A planner can choose a new action, including entering the same text.
/// A correction never resends a previous dispatch on its own.
extension TaskExecution {
    /// A replan runs exactly the chosen fragment. The earlier goals stay
    /// available to this thread, but the abandoned suffix is not executable.
    func schedule(_ decision: TaskDecision, controller: TaskController) {
        var choice = decision
        controller.inputHistory.plan(choice)
        if choice.outcome == .replan {
            choice.replace = .all
            searchEntries = SearchEntryHistory()
            searchEvidence = nil
            submitted = nil
            controller.literalEdit = nil
            if let input = controller.composition, choice.steps.first.map(input.continues) != true {
                controller.composition = nil
            }
        }
        if pending.isEmpty, !controller.afterSelection.isEmpty,
           choice.replace != .insert || choice.steps.contains(where: { $0.kind != .refresh }) {
            pending = controller.afterSelection
            controller.afterSelection = []
        }
        if choice.replace == .all { controller.afterSelection = [] }
        pending = replacement(choice)
        for (index, step) in choice.steps.enumerated() {
            if let goal = controller.inputHistory.goal(step.inputIndex) { pending[index].inputGoal = goal }
            if step.kind == .query, !controller.originalQueries.contains(step.text) {
                controller.originalQueries.append(step.text)
            }
        }
    }

    /// When a definite pre-dispatch refusal left no live view and even
    /// observation failed, the thread can still cite earlier evidence.
    func finishFromArchive(after failure: Error) throws {
        guard current == nil, !lastInputUnresolved, let planner,
              let controller, controller.standalone, controller.entry == .delegated,
              trace.last(where: { $0["op"] as? String != "observe" })?["outcome"] as? String == "not_dispatched",
              !memory.pages.isEmpty || !controller.pictures.isEmpty || !controller.deliveredImages.isEmpty
        else { throw failure }
        try check()
        controller.stoppedAt = (failure as? IPhoneUseError)?.code
        let decision = try consult(planner, page: nil, reason: """
            No live view after refusal. Answer from existing evidence or say what is missing.
            """, reviewOnly: true)
        note = decision.note
        guard decision.outcome == .answer, decision.steps.isEmpty else { throw failure }
    }

    func reviewedDecision(_ planner: TaskPlanner, on initial: TaskPage, reason: IPhoneUseError?,
                          controller: TaskController) throws -> (TaskPage, TaskDecision) {
        var page = initial
        defer { controller.repairHint = nil }
        while true {
            recordView(page, controller: controller)
            let decision: TaskDecision
            do {
                decision = try consult(planner, page: page, reason: reason?.description)
            } catch let error as IPhoneUseError where error.code == "task_bad_review" {
                try rejectPlan(.format, controller: controller)
                page = try reviewPage(after: page, controller: controller)
                continue
            }
            guard decision.outcome != .blocked else { return (page, decision) }
            if decision.outcome != .replan, !controller.proposed.isEmpty, decision.replace == .insert,
               decision.steps.count == 1, decision.steps.first?.kind == .refresh {
                controller.repairHint = "Review the new observation. Proposal still held. Finish or choose a route."
                page = try reviewPage(after: page, controller: controller, force: true)
                continue
            }
            guard decision.outcome == .proceed, controller.proposed.isEmpty else { return (page, decision) }
            try rejectPlan(.proposal, controller: controller)
            page = try reviewPage(after: page, controller: controller)
        }
    }

    private func reviewPage(after page: TaskPage, controller: TaskController,
                            force: Bool = false) throws -> TaskPage {
        try check()
        guard let latest = current, !lastInputUnresolved else { throw Self.noFrame }
        let next = latest === page && (force || page.age > TaskPage.refreshInterval) ? try refresh(page) : latest
        try validate(next)
        if !controller.proposed.isEmpty, next !== page {
            try controller.start?.verifyDestination(next)
            try requireContext(controller.gate, on: next)
        }
        try remember(next, controller: controller)
        return next
    }

    private func rejectPlan(_ issue: DecisionIssue, controller: TaskController) throws {
        controller.review = nil
        guard controller.entry == .delegated, !lastInputUnresolved else { throw TaskPlan.invalid }
        controller.rejectedPlans.append(issue.rawValue)
        controller.repairHint = issue.advice
    }

    private enum DecisionIssue: String {
        case format, proposal

        var advice: String {
            switch self {
            case .format:
                "No proposed step ran. For answer cite delivered observations, no steps. For act return one " +
                "sequence. Use current references for select and screen points for point."
            case .proposal:
                "Proceed needs a held proposal and only the current image ID. Otherwise choose act, answer or blocked."
            }
        }
    }
}

import Foundation

/// Correction happens before admission. It never turns a refused, dispatched
/// or unresolved device operation into a second attempt.
extension TaskExecution {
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
            if !controller.proposed.isEmpty, decision.replace == .insert,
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

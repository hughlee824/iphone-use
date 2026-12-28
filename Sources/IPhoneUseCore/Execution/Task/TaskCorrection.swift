import Foundation

/// Correction happens before admission. It never turns a refused, dispatched
/// or unresolved device operation into a second attempt.
extension TaskExecution {
    /// The last permitted operation can contain the answer. The thread may
    /// use that evidence without a refresh, an extra action or a new budget.
    func finishFromEvidence(at limit: IPhoneUseError) throws {
        guard let controller, controller.entry == .delegated, let planner,
              decisions < TaskController.turnLimit, !lastInputUnresolved else { throw limit }
        try check(reviewOnly: true)
        if let page = current {
            guard controller.standalone || !page.frame.visual else { throw limit }
            try remember(page, controller: controller)
        } else {
            // A refusal invalidates the old target. Historical content can
            // still support a final answer, but no current control exists.
            guard controller.standalone, trace.last?["outcome"] as? String == "not_dispatched",
                  !memory.pages.isEmpty || !controller.pictures.isEmpty || !controller.deliveredImages.isEmpty
            else { throw limit }
        }
        controller.stoppedAt = limit.code
        let decision = try consult(planner, page: current, reason: """
            All device actions have been used. Answer from existing evidence or say what is missing.
            """, reviewOnly: true)
        note = decision.note
        guard decision.outcome == .answer, decision.steps.isEmpty else { throw limit }
    }

    func reviewedDecision(_ planner: TaskPlanner, on initial: TaskPage, reason: IPhoneUseError?,
                          controller: TaskController) throws -> (TaskPage, TaskDecision) {
        var page = initial
        defer { controller.repairHint = nil }
        while true {
            recordView(page, controller: controller)
            let decision: TaskDecision
            do {
                let proposal = try consult(planner, page: page, reason: reason?.description)
                decision = controller.composition?.continuing(proposal, on: page) ?? proposal
            } catch let error as IPhoneUseError where error.code == "task_bad_review" {
                try rejectPlan(.format, controller: controller)
                page = try reviewPage(after: page, controller: controller)
                continue
            }
            guard decision.outcome != .blocked else { return (page, decision) }
            if !controller.proposed.isEmpty, decision.steps.count == 1, decision.steps.first?.kind == .refresh {
                controller.repairHint = "Review the new observation. Proposal still held. Finish or choose a route."
                page = try reviewPage(after: page, controller: controller, force: true)
                continue
            }
            guard let issue = problem(with: decision, on: page, controller: controller) else { return (page, decision) }
            try rejectPlan(issue, controller: controller)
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
        case format, selection, queries, length, proposal

        var advice: String {
            switch self {
            case .format:
                "No proposed step ran. For answer cite delivered observations, no steps. For act return one " +
                "sequence. Use choose for a visible result. Only step one may select, point or refresh."
            case .selection:
                "Selection was not on the current AX page. Use a visible named control on the latest image and AX."
            case .queries:
                "Search only literal phrases from the goal. Never duplicate a pending or issued query."
            case .length:
                "Too many steps. Return only the next safe segment, with at most eight new steps."
            case .proposal:
                "Proceed needs a held proposal and only the current image ID. Otherwise choose act, answer or blocked."
            }
        }
    }

    private func problem(with decision: TaskDecision, on page: TaskPage,
                         controller: TaskController) -> DecisionIssue? {
        guard controller.entry == .delegated else { return nil }
        if decision.outcome == .proceed {
            return !controller.proposed.isEmpty && pending.isEmpty && completed.isEmpty &&
                decision.steps.isEmpty && decision.sources == [page.frame.observation] ? nil : .proposal
        }
        // An intent is the thread's plan, not a second definition of
        // success. The answer can come from an entirely different route.
        guard !decision.steps.isEmpty else { return nil }
        if let first = decision.steps.first, first.kind == .select,
           !page.frame.elements.contains(where: { page.frame.observation + ":" + $0.ref == first.text }) {
            return .selection
        }
        let proposed = replacement(decision)
        guard proposed.count <= 16 else { return .length }
        var known = controller.issued
        for step in proposed where step.kind == .query {
            guard known.insert(step.text).inserted,
                  controller.originalQueries.contains(step.text) || TaskString.contains(plan.goal, step.text)
            else { return .queries }
        }
        return nil
    }
}

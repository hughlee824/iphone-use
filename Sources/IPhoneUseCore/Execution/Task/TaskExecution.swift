import Foundation

typealias TaskReply = [String: Any]

protocol TaskPlanner: AnyObject {
    func decide(_ context: TaskReply, png: Data) throws -> TaskDecision
    func close()
}

struct TaskDecision {
    let steps: [TaskStep]
    let note: String
    var outcome: TaskReview.Outcome?
    var replace: TaskReview.Replacement = .all
    var sources: [String] = []
}

extension SessionClient {
    public static func task(session: String, reference: String, data: Data, evidence: URL? = nil,
                            cancelled: @escaping () -> Bool = { false }) throws -> [String: Any] {
        let source = try ObservationReference(reference)
        guard source.node == nil else { throw TaskPlan.invalid }
        let plan = try TaskPlan(data)
        if plan.steps.contains(where: { [.read, .find, .gallery, .query, .choose].contains($0.kind) }) {
            TaskRecognition.prewarm()
        }
        let planner = plan.mayDelegate ? CodexTaskPlanner(cancelled: cancelled) : nil
        let run = TaskExecution(session: session, plan: plan, evidence: evidence, planner: planner,
                                cancelled: cancelled) { operation, fields in
            try call(session: session, operation: operation, fields: fields)
        }
        return run.run(reference: source.observation)
    }
}

/// Same device engine as the individual tools. The local interpreter holds only
/// one current page, with no control of the device outside the session queue.
final class TaskExecution {
    typealias Request = (String, TaskReply) throws -> TaskReply
    let session: String
    let plan: TaskPlan
    let request: Request
    let evidence: URL?
    let planner: TaskPlanner?
    let cancelled: () -> Bool
    let lease = UUID().uuidString
    let deadline: TimeInterval
    var reader: TaskPage.Reader = TaskVision.read
    var controller: TaskController?
    var current: TaskPage?
    var latest: TaskReply?
    var lastFacts: TaskReply = [:]
    var scope: String?
    var receipts: [TaskReply] = []
    var trace: [TaskReply] = []
    var completed: [TaskReply] = []
    var pending: [TaskStep]
    var memory = TaskEvidence()
    var decisions = 0
    var note: String?
    var submitted: String?
    var searchEvidence: TaskSearchEvidence?
    var observations = Set<String>()
    var recovered = Set<String>()
    // Duplicate suppression only. Never a source of coordinates for input.
    var releasedTap: (image: Data, point: CGPoint)?
    var lastInputUnresolved = false
    var controlRecoveryAttempted = false
    var archiveErrors: [String] = []

    init(session: String, plan: TaskPlan, evidence: URL? = nil, planner: TaskPlanner? = nil,
         cancelled: @escaping () -> Bool = { false }, request: @escaping Request) {
        self.session = session
        self.plan = plan
        self.pending = plan.steps
        self.evidence = evidence
        self.planner = planner
        self.cancelled = cancelled
        self.request = request
        self.deadline = ProcessInfo.processInfo.systemUptime + (planner == nil ? 90 : 210)
    }

    var atActionLimit: Bool {
        let available = controller.map { 48 - $0.priorOperations } ?? 24
        return trace.count >= available || completed.count >= 16
    }

    func check(reviewOnly: Bool = false) throws {
        guard !cancelled() else { throw IPhoneUseError("task_cancelled", "Stopped before the next operation") }
        guard reviewOnly || !atActionLimit, ProcessInfo.processInfo.systemUptime < deadline else {
            throw IPhoneUseError("task_limit", "Stopped at the local execution limit")
        }
    }

    func run(reference: String?) -> TaskReply {
        if controller?.entry == .delegated { memory = TaskEvidence(delegated: true) }
        defer {
            controller?.finishPlanning()
            planner?.close()
        }
        var error: Error?
        do {
            let initial = try reference.map(inspect) ?? initialObservation()
            try controller?.start?.verifyOrigin(initial)
            let page = try start(initial)
            scope = page.frame.bundle
            guard scope != nil else { throw Self.noScope }
            if let controller {
                try drive(controller, on: page)
            } else {
                try interpret(page)
            }
        } catch let failure as IPhoneUseError where failure.code == "task_limit" && atActionLimit {
            do { try finishFromEvidence(at: failure) } catch let finalError { error = finalError }
        } catch let failure {
            error = failure
        }
        // The caller needs real controls on handoff. Never turn a historical
        // label or frame-only reading receipt into a current AX reference.
        let finalRead = controller?.standalone == true && controller?.review?.outcome == .answer &&
            !lastInputUnresolved && error == nil
        if let page = current, page.frame.visual, !finalRead {
            do { _ = try refresh(page) } catch let failure { error = error ?? failure }
        }
        return report(error)
    }

    private func interpret(_ initial: TaskPage) throws {
        var page = initial
        var reason: String?
        while true {
            try check()
            if pending.isEmpty || reason != nil {
                // Automatic selection spends no additional model turn for a
                // fully handled caller plan, even with fallback enabled.
                if plan.provider == .auto, decisions == 0, reason == nil, !plan.steps.isEmpty { return }
                guard let planner else { return }
                page = try full(page)
                let decision = try consult(planner, page: page, reason: reason)
                note = decision.note
                if decision.steps.isEmpty {
                    guard reason == nil else { throw IPhoneUseError("task_handoff", decision.note) }
                    return
                }
                pending = decision.steps
                reason = nil
            }
            guard let step = pending.first else { return }
            do {
                page = try execute(step, on: page)
                completed.append(["step": step.value, "observation": page.frame.observation])
                pending.removeFirst()
            } catch let failure as IPhoneUseError {
                guard planner != nil, decisions < 4, !lastInputUnresolved,
                      Self.replannable.contains(failure.code), let fresh = current else { throw failure }
                page = fresh
                reason = failure.description
            }
        }
    }

    private static let replannable: Set<String> = [
        "task_target_missing", "task_ambiguous", "task_search_unavailable", "task_read_end", "task_gallery_missing"
    ]

    func consult(_ planner: TaskPlanner, page: TaskPage?, reason: String?,
                 reviewOnly: Bool = false) throws -> TaskDecision {
        if let page { try validate(page) } else if !reviewOnly { throw Self.noFrame }
        guard decisions < (controller == nil ? 4 : TaskController.turnLimit) else {
            throw IPhoneUseError("task_limit", "Reached the planner turn limit. Review the latest evidence.")
        }
        guard !lastInputUnresolved || reviewOnly else {
            throw IPhoneUseError("task_handoff", "Inspect the last screen before deciding how to continue")
        }
        let context = reviewContext(page: page, reason: reason, reviewOnly: reviewOnly)
        decisions += 1
        let next: TaskDecision
        if let controller, let planner = planner as? CodexTaskPlanner {
            next = try review(planner, context: context, page: page, controller: controller)
        } else {
            next = try planner.decide(context, png: page?.png() ?? controller?.pictures.last?.png ?? Data())
        }
        try check(reviewOnly: reviewOnly)
        if controller?.entry == .delegated {
            controller?.decisionFrame = page?.frame
            controller?.review = next
        }
        return next
    }

    private func reviewContext(page: TaskPage?, reason: String?, reviewOnly: Bool) -> TaskReply {
        let actions = trace.map { item in
            item.filter {
                ["op", "outcome", "sourceObservationID", "afterObservationID", "selection", "progress",
                 "taskControlLoss", "transportStatus", "rejectedObservationID", "contactReleaseQueued",
                 "keyboardReleaseQueued", "charactersQueued", "focusTapQueued", "writeUncertain"].contains($0.key)
            }
        }
        var context: TaskReply = ["goal": plan.goal, "completed": completed, "remaining": pending.map(\.value),
                                  "evidence": memory.pages, "actions": actions]
        describeSearch(on: page, context: &context)
        context["obstacle"] = reason
        guard let page else {
            context["archivedOnly"] = true
            context["readOnly"] = true
            context["obstacleCode"] = controller?.stoppedAt
            context["reading"] = controller?.reading
            return context
        }
        context["observation"] = page.frame.observation
        context["ax"] = page.planningText
        if page.frame.applicationSheet == true { context["presentation"] = "applicationSheet" }
        if page.frame.galleryPane != nil && page.delegated { context["mediaPane"] = true }
        if let controller {
            context["turnsRemaining"] = TaskController.turnLimit - decisions
            if controller.sameView { context["sameView"] = true }
            if reason != nil {
                context["obstacleCode"] = controller.stoppedAt
                context["inputUnresolved"] = lastInputUnresolved
            }
            context["queryContinuation"] = controller.composition?.context(on: page)
            context["decisionFeedback"] = controller.repairHint
            context["verifiedStart"] = controller.initialContext
            context["readOnly"] = reviewOnly
            context["criteria"] = controller.criteria.context
            context["reading"] = controller.reading
            context["remainingQueries"] = controller.originalQueries.filter { !controller.issued.contains($0) }
            let entered = controller.originalQueries.filter {
                controller.edits[$0] != nil && !controller.issued.contains($0)
            }
            if !entered.isEmpty { context["enteredQueries"] = entered }
            if controller.stoppedAt == "task_search_scope" || (!page.frame.hasKeys &&
                (pending + controller.proposed).contains(where: { $0.kind == .query })) {
                context["searchControls"] = page.scopeOptions
            }
        }
        if let controller, !controller.proposed.isEmpty {
            context["proposedSteps"] = controller.proposed.map(\.value)
        }
        return context
    }

    private func report(_ error: Error?) -> TaskReply {
        var result: TaskReply = [
            "session": session, "ok": error == nil, "goal": plan.goal, "provider": decisions == 0 ? "agent" : "codex",
            "automaticReplayAllowed": false, "completed": completed, "remaining": pending.map(\.value),
            "steps": trace, "actionReceipts": receipts, "evidence": memory.pages,
            "evidenceTruncated": memory.truncated, "plannerTurns": decisions,
            "next": error == nil ? "review_evidence" : "handoff", "inputUnresolved": lastInputUnresolved
        ]
        result["observation"] = latest
        result["plannerNote"] = note
        if let controller {
            let starting = controller.start != nil && controller.entry == .local
            result["execution"] = starting ? "start-local" : controller.entry.rawValue
            result["initialContext"] = controller.initialContext
            result["lastObstacle"] = controller.stoppedAt
            if !controller.reading.isEmpty { result["reading"] = controller.reading }
            result["plannerOutcome"] = controller.review?.outcome?.rawValue
            if !controller.plannerTiming.isEmpty { result["plannerTiming"] = controller.plannerTiming }
            result["sources"] = controller.review?.sources
            result["revision"] = controller.revisions
            if !controller.rejectedPlans.isEmpty { result["rejectedPlans"] = controller.rejectedPlans }
            if !cancelled(), !lastInputUnresolved, let page = current,
               let failure = error as? IPhoneUseError, Self.canRefer.contains(failure.code),
               controller.entry != .delegated, let token = try? suspend(on: page) {
                if failure.code == "task_search_scope" { result["searchControls"] = page.scopeOptions }
                result["ticket"] = token
                result["next"] = "need_decision"
            }
        }
        if !archiveErrors.isEmpty { result["archiveErrors"] = archiveErrors }
        if let error {
            let code = (error as? IPhoneUseError)?.code ?? "task_interrupted"
            result["stopReason"] = code
            result["error"] = ["code": code, "message": String(describing: error)]
        }
        return result
    }

    static let noScope = IPhoneUseError("task_context_changed", "Check the foreground app, display and active screen")
    static let noFrame = IPhoneUseError("task_frame_missing", "Observe again before new input. Never replay input.")
}

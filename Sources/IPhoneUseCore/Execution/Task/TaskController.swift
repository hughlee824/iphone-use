import Foundation

/// The public entry point chooses who can plan. Local requests have no provider
/// switch, model options or implicit fallback to a second agent.
public enum TaskEntry: String { case local = "run-local", resume = "resume-local", delegated = "delegate-codex" }

final class TaskController {
    static let turnLimit = 8
    let entry: TaskEntry
    let recognition = TaskRecognitionCache()
    let plan: TaskPlan
    let options: TaskReply
    let checkpoint: TaskReply?
    let priorOperations: Int
    let revisions: Int
    var archive = TaskPictures()
    var pictures: [TaskPictures.Picture] { archive.pictures }
    private(set) var attempted = Set<String>()
    var routeReady: PreparedRoute?
    var preparing: PlannerJob<Void>?
    var criteria = TaskCriteria()
    var reading: [TaskReply] = []
    var expansions = Set<String>()
    var openedMenu = false
    var galleryAfterChoice: TaskStep?
    var start: TaskStart?
    var initialContext: TaskReply?
    /// Held outside the executable queue until the planner has seen the
    /// initial scope. A correction or a refusal discards the proposal.
    var proposed: [TaskStep] = []
    var stoppedAt: String?
    var repairHint: String?
    var rejectedPlans: [String] = []
    var sameView = false
    // Preserve refinement order when a correction is needed. Order belongs
    // to the original instructions, not to the lexicographic order of words.
    var originalQueries: [String] = []
    var queryViews: [(query: String, observation: String)] = []
    var gate: [String] = []
    var issued = Set<String>()
    var edits: [String: TaskSearchEdit] = [:]
    var composition: TaskPendingComposition?
    var suggestedQueries = Set<String>()
    var review: TaskDecision?
    private(set) var plannerTiming: [TaskReply] = []
    var decisionFrame: TaskFrame?
    var delivered = Set<String>()
    var history = TaskReviewHistory()
    var reviews = TaskReviewMemory()
    var deliveredImages = Set<String>()
    var shareHistory = false
    var standalone = false
    var needsOpeningImage: Bool {
        plan.app == nil || start == nil || start?.scopeTitle != nil || !gate.isEmpty
    }

    init(entry: TaskEntry, fields: TaskReply,
         loadCheckpoint: (String) throws -> TaskReply = { _ in throw TaskCheckpoint.expired }) throws {
        self.entry = entry
        options = entry == .delegated ? fields : [:]
        if entry == .resume {
            // A ticket can only be consumed once. Parse the correction before requesting it.
            let correction = try TaskCorrection(fields)
            let checkpoint = try loadCheckpoint(correction.ticket)
            self.checkpoint = checkpoint
            guard let goal = TaskPlan.descriptionText(checkpoint["goal"]),
                  let prior = checkpoint["operations"] as? Int, (0..<48).contains(prior),
                  let count = checkpoint["revisions"] as? Int, (0..<4).contains(count) else {
                throw TaskCheckpoint.expired
            }
            plan = try TaskPlan(goal: goal, app: nil, delegated: false,
                                steps: correction.applying(to: checkpoint))
            priorOperations = prior
            revisions = count + 1
            issued = Set(checkpoint["issued"] as? [String] ?? [])
            guard !plan.steps.contains(where: { $0.kind == .query && issued.contains($0.text) }) else {
                throw TaskPlan.invalid
            }
            return
        }
        checkpoint = nil
        let shared: Set<String> = ["goal", "app", "require"]
        let keys = entry == .local ? shared.union(TaskRoute.keys) : shared.union(["model", "effort", "bounds"])
        guard Set(fields.keys).isSubset(of: keys), let goal = TaskPlan.descriptionText(fields["goal"]),
              fields["bounds"] == nil || TaskPlan.descriptionText(fields["bounds"]) != nil,
              fields["app"] == nil || TaskPlan.text(fields["app"], max: 255) != nil,
              let gate = (fields["require"] ?? []) as? [String], gate.count <= 6,
              gate.allSatisfy({ TaskPlan.text($0) != nil }) else { throw TaskPlan.invalid }
        self.gate = gate
        let route = entry == .local ? try TaskRoute(fields.filter { TaskRoute.keys.contains($0.key) }) : nil
        plan = try TaskPlan(goal: goal, app: fields["app"] as? String, delegated: entry == .delegated,
                            steps: route?.compile() ?? [])
        priorOperations = 0
        revisions = 0
    }

    /// Both a failed connection and a finished run must join the startup
    /// jobs before their shared planner can close its transport.
    func finishPlanning() {
        routeReady?.cancelAndJoin()
        preparing?.cancelAndJoin()
    }

    /// The elapsed interval includes work overlapped with device I/O. Only
    /// the remaining wait is directly attributable to the planner on this path.
    func take<Value>(_ job: PlannerJob<Value>, phase: String, overlap: (() throws -> Void)? = nil) throws -> Value {
        try job.take(overlap: overlap) { elapsed, wait in
            let sample: TaskReply = ["phase": phase, "elapsedSeconds": elapsed, "waitSeconds": wait,
                                     "overlapSeconds": elapsed - wait]
            self.plannerTiming.append(sample.merging(job.metrics) { value, _ in value })
        }
    }

    func preserve(_ page: TaskPage, anchor: Bool = false, opening: Bool = false) {
        guard entry == .delegated || shareHistory, !page.frame.interrupted, !page.frame.hasKeys else { return }
        let priority: TaskPictures.Priority = opening && entry == .delegated ? .opening : (anchor ? .anchor : .ordinary)
        savePicture(page, priority: priority)
    }

    /// An inline filter can show its results above a keyboard. Keep this
    /// association after leaving the page, even when AX omitted the query.
    func preserveQuery(_ query: String, on page: TaskPage, live: Bool) {
        guard entry == .delegated, !page.frame.interrupted, !page.frame.hasKeys || live else { return }
        queryViews.append((query, page.frame.observation))
        savePicture(page, priority: .result)
    }

    /// An explicit typing prerequisite can require seeing the empty field.
    /// Reuse the frame that sourced the edit, even with the keyboard open.
    func preserveSearchOrigin(_ page: TaskPage) {
        guard entry == .delegated, criteria.literalInput || criteria.idle, !page.frame.interrupted else { return }
        savePicture(page, priority: .origin)
    }

    private func savePicture(_ page: TaskPage, priority: TaskPictures.Priority) {
        let id = page.frame.observation
        guard !deliveredImages.contains(id) else { return }
        archive.save(page, priority: priority, delegated: entry == .delegated,
                     prior: history.previousImage(page.frame.digest))
    }

    func images(for result: TaskReply) -> [[String: String]] {
        guard let latest = result["observation"] as? TaskReply, let current = latest["result"] as? TaskReply,
              let ref = current["observation"] as? String, let evidence = result["evidence"] as? [TaskReply]
        else { return [] }
        let known = Set(evidence.compactMap { $0["observation"] as? String })
        var available = 6 << 20
        return pictures.compactMap { image in
            guard image.id != ref, known.contains(image.id), let png = image.png, png.count <= available
            else { return nil }
            available -= png.count
            return ["observation": image.id, "png": png.base64EncodedString()]
        }
    }

    func record(_ step: TaskStep, on page: TaskPage) throws {
        guard [.query, .choose, .navigate, .select, .point].contains(step.kind) else { return }
        guard step.kind != .query || !issued.contains(step.text) else {
            throw IPhoneUseError("task_repeat", "This search was already issued. Inspect its result.")
        }
        if entry == .delegated { return }
        // Suppress a true planning loop, not a more precise request for
        // the same title, scope or caption after a failed lookup.
        let signature = quoted([page.frame.observation, step.resultKind.rawValue, step.value] as [Any])
        guard attempted.insert(signature).inserted else {
            throw IPhoneUseError("task_repeat", "Choose a different action on this page")
        }
    }
}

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

    static let noFrame = IPhoneUseError("task_frame_missing", "Observe again before new input. Never replay input.")
}

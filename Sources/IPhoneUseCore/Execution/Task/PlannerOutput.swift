import Foundation

/// A single advisory wake-up for read-only work on the device queue. No
/// partial response or target ever crosses to that queue. The planner still
/// requires a completed turn in its own thread and the full decision schema.
final class PlannerOutput {
    private let available = DispatchSemaphore(value: 0)
    private let review: Bool
    private let proposal: Bool
    private let visualChoice: Bool
    private var suffix = ""
    private var held = false
    private(set) var firstDelta: TimeInterval?
    private(set) var signalled = false
    private(set) var pointHint = false
    var metrics: TaskReply = [:]

    init(review: Bool = false, proposal: Bool = false, visualChoice: Bool = false) {
        self.review = review
        self.proposal = proposal
        self.visualChoice = review && visualChoice
    }

    // Only the worker that drains this turn writes these fields.
    func receive(_ event: TaskReply, thread: String, turn: String) {
        guard !signalled, event["id"] == nil, event["method"] as? String == "item/agentMessage/delta",
              let params = event["params"] as? TaskReply,
              params["threadId"] as? String == thread, params["turnId"] as? String == turn,
              let chunk = params["delta"] as? String, !chunk.isEmpty else { return }
        if firstDelta == nil { firstDelta = CodexPipe.now }
        let window = suffix + chunk.filter { !$0.isWhitespace }
        suffix = String(window.suffix(48))
        if review {
            guard mayNeedFreshView(window) else { return }
            pointHint = visualChoice && window.contains(#""op":"point""#)
        } else {
            // A held proposal can be reviewed from the actual opening image.
            // Defer its single refresh to the inspection turn. If a hint is
            // missed, the completed plan still decides whether to refresh.
            if window.contains(#""inspectFirst""#) { held = true }
            guard !held, window.contains(#""queries":[""#) || window.contains(#""queries":[{"#)
                || window.contains(#""route":[""#)
                || window.contains(#""scan":{"#) || window.contains(#""selection":{"#) else { return }
        }
        signalled = true
        available.signal()
    }

    // Optional fields may precede the operation, even across deltas. A
    // missing hint simply leaves observation until after the completed turn.
    // Empty answers and explicit refresh requests need no speculative read.
    private func mayNeedFreshView(_ window: String) -> Bool {
        // A proposal can authorize steps without spelling them out again.
        // This hint wakes only the observer. A completed decision is still required.
        if proposal, window.contains(#""outcome":"proceed""#) { return true }
        // On an image-only page "act" can mean "show me the next image".
        // Leave AX idle for that case, including split or very late tokens.
        if !visualChoice && window.contains(#""outcome":"act""#) { return true }
        return TaskStep.Kind.allCases.contains { kind in
            kind != .refresh && window.contains(#""op":""# + kind.rawValue + "\"")
        }
    }

    func finish() { available.signal() }
    func wait() { available.wait() }
}

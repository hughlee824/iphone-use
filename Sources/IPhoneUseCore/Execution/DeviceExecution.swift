import Foundation

/// One command on the serial device queue. Every caller, including a local batch, uses the
/// same observation cache and consumes the same one-shot dispatch right. A failed read can
/// be replaced by another read. It can never re-enter the dispatch closure.
final class DeviceExecution {
    typealias Receipt = [String: Any]
    private let observations: ObservationCache
    private let now: () -> TimeInterval
    private var attempted = false
    private(set) var timings = [String: Double]()

    init(observations: ObservationCache, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.observations = observations
        self.now = now
    }

    static func uncertain(_ error: Error) -> Bool {
        (error as? ActionFailure)?.possiblyExecuted ?? (error as? TransportError)?.possiblySent ?? false
    }

    func dispatch(_ send: () throws -> Receipt) throws -> Receipt {
        guard !attempted else {
            throw ActionFailure(code: "dispatch_already_attempted", description: "Inspect the previous receipt",
                                possiblyExecuted: true, requiresObservation: true)
        }
        attempted = true
        let previous = observations.beginAction()
        do {
            let result = try measure("dispatch", send)
            observations.finishAction(previous: previous, dispatched: true)
            return result
        } catch {
            observations.finishAction(previous: previous, dispatched: Self.uncertain(error))
            throw error
        }
    }

    /// A rejection can publish the frame that stopped the input. It is never a post-input receipt.
    func publish(_ capture: CapturedObservation) throws -> Receipt {
        try measure("publish") { try observations.store(capture) }
    }

    func observe(afterAction: Bool = false, _ read: () throws -> CapturedObservation)
        throws -> (result: Receipt, capture: CapturedObservation) {
        observations.invalidate(afterAction ? "post_action_capture" : "superseded")
        let image = try measure("perception", read)
        return (try publish(image), image)
    }

    private func measure<T>(_ key: String, _ body: () throws -> T) rethrows -> T {
        let start = now()
        defer { timings[key, default: 0] += max(0, now() - start) * 1000 }
        return try body()
    }
}

/// Facts shared by batch, task and recovery. A send with no acknowledgement
/// still needs observation. It never proves an effect or authorizes a retry.
enum DeviceDispatch {
    case completed, sentUnconfirmed, other

    init(_ reply: [String: Any], facts: [String: Any]) {
        let outcome = reply["outcome"] as? String
        if outcome == "completed", reply["ok"] as? Bool == true {
            self = .completed
        } else if outcome == "unknown", facts["transportStatus"] as? String == "sent",
                  (reply["error"] as? [String: Any])?["code"] as? String == "native_input_unacknowledged" {
            self = .sentUnconfirmed
        } else {
            self = .other
        }
    }
}

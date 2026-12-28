import Foundation

extension SessionClient {
    public static func batch(
        session: String, reference: String, data: Data, cancelled: @escaping () -> Bool = { false }
    ) throws -> [String: Any] {
        let ref = try ObservationReference(reference)
        guard ref.node == nil else { throw BatchPlan.invalid }
        let plan = try BatchPlan(data)
        return BatchExecution(session: session, cancelled: cancelled) { operation, fields in
            var request = fields
            // Label, value and progress checks depend on complete candidate visibility.
            if operation != "batch-inspect" { request["includeBatchFrame"] = true }
            return try call(session: session, operation: operation, fields: request)
        }.run(plan, reference: ref.observation)
    }
}

// Keep the loop on the caller's side of the session socket. Cancellation leaves at
// most the current primitive in flight. Each subsequent primitive independently
// passes normal host admission, including a current observation and live guard.
final class BatchExecution {
    typealias Reply = [String: Any]
    typealias Request = (String, Reply) throws -> Reply
    let session: String
    let request: Request
    let cancelled: () -> Bool
    let deadline: TimeInterval
    let now: () -> TimeInterval
    var latest: Reply?
    var receipts: [Reply] = []
    var steps: [Reply] = []
    var completed = 0
    var initial: BatchFrame?

    init(session: String, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         cancelled: @escaping () -> Bool = { false }, request: @escaping Request) {
        self.session = session
        self.now = now
        deadline = now() + 45
        self.request = request
        self.cancelled = cancelled
    }

    func run(_ plan: BatchPlan, reference: String) -> Reply {
        var reply: Reply = ["session": session, "ok": false, "automaticReplayAllowed": false]
        do {
            let frame = try inspect(reference, first: true)
            initial = frame
            switch plan {
            case .edit(let edits): try edit(edits, in: frame)
            case .watch(let tap, let labels): try watch(tap, labels: labels, in: frame)
            case .find(let container, let label):
                var find = BatchFind(container: container, label: label)
                var current = frame
                while let fields = try find.next(in: current) {
                    current = try dispatch("swipe", fields, from: current)
                }
                completed = 1
            }
            try checkTime()
            reply["ok"] = true
        } catch {
            let reason = (error as? IPhoneUseError)?.code ?? "batch_interrupted"
            reply["stopReason"] = reason
            reply["error"] = ["code": reason, "message": String(describing: error)]
        }
        reply["steps"] = steps
        reply["completed"] = completed
        reply["actionReceipts"] = receipts
        reply["observation"] = latest
        return reply
    }

    private func inspect(_ ref: String, first: Bool = false, attached: Any? = nil) throws -> BatchFrame {
        try checkTime()
        let reply: Reply
        if let attached {
            reply = ["ok": true, "frame": attached]
        } else {
            reply = try request("batch-inspect", ["reference": ref, "includeObservation": first])
        }
        guard reply["ok"] as? Bool == true, let raw = reply["frame"] as? Reply else {
            throw failure(reply, "batch_inspection_failed")
        }
        let frame = try JSONDecoder().decode(BatchFrame.self, from: jsonData(raw))
        guard frame.observation == ref, initial.map({ $0.context == frame.context && $0.screen == frame.screen })
            ?? true else { throw IPhoneUseError("batch_context_changed", "The display or foreground app changed") }
        if first, let result = reply["result"] as? Reply { latest = ["ok": true, "result": result] }
        try checkTime()
        return frame
    }

    func checkTime() throws {
        guard !cancelled() else { throw IPhoneUseError("batch_cancelled", "Stopped before the next operation") }
        guard now() < deadline else { throw IPhoneUseError("batch_timeout", "Local plan reached its deadline") }
    }

    func dispatch(_ operation: String, _ fields: Reply, from frame: BatchFrame) throws -> BatchFrame {
        try checkTime()
        guard frame.stable else { throw IPhoneUseError("batch_unstable", "Inspect the unstable screen") }
        latest = nil
        var reply = try request(operation, fields)
        let projection = reply.removeValue(forKey: "batchFrame")
        let after = reply["observation"] as? Reply
        latest = after
        let result = reply["result"] as? Reply ?? [:]
        record(operation, reply: reply, result: result)
        let dispatch = DeviceDispatch(reply, facts: result)
        guard operation == "text-finish"
            ? dispatch == .completed && result["pasteboardRestoreAcknowledged"] as? Bool == true
            : dispatch == .sentUnconfirmed || dispatch == .completed else {
            throw failure(reply, "batch_dispatch_failed")
        }
        guard operation == "text-finish" || result["sourceObservationID"] as? String == frame.observation,
            let after, after["ok"] as? Bool == true, let details = after["result"] as? Reply,
            let ref = result["afterObservationID"] as? String, ref != frame.observation,
            details["observation"] as? String == ref else {
            throw IPhoneUseError("batch_observation_failed", "No matching post-action observation. Do not replay.")
        }
        return try inspect(ref, attached: projection)
    }

    private func record(_ operation: String, reply: Reply, result: Reply) {
        receipts.append(reply.filter { $0.key != "observation" })
        var step: Reply = ["op": operation]
        for key in ["id", "outcome", "requiresObservation", "error"] { step[key] = reply[key] }
        for key in ["afterObservationID", "pasteboard", "transportStatus", "pasteboardRestoreAcknowledged",
                    "transactionID", "recovery", "focusTapQueued", "writeUncertain"] {
            step[key] = result[key]
        }
        steps.append(step)
    }

    private func failure(_ reply: Reply, _ fallback: String) -> IPhoneUseError {
        let error = reply["error"] as? Reply
        return IPhoneUseError(error?["code"] as? String ?? fallback,
                              error?["message"] as? String ?? "Inspect progress before any new action")
    }

    func refresh(after frame: BatchFrame, before cutoff: TimeInterval? = nil) throws -> BatchFrame {
        try checkTime()
        var observed = try request("observe", [:])
        let projection = observed.removeValue(forKey: "batchFrame")
        latest = observed
        guard observed["ok"] as? Bool == true, let result = observed["result"] as? Reply,
              let ref = result["observation"] as? String, ref != frame.observation else {
            throw failure(observed, "batch_observation_failed")
        }
        if let cutoff, now() >= cutoff {
            throw IPhoneUseError("batch_wait_timeout", "Expected a unique visible label")
        }
        return try inspect(ref, attached: projection)
    }

    private func watch(_ tap: CGPoint?, labels: [String], in frame: BatchFrame) throws {
        var current = frame
        if let tap {
            guard !frame.elements.contains(where: { $0.label == labels[0] }) else {
                throw IPhoneUseError("batch_already_visible", "The expected label was already visible")
            }
            current = try dispatch("tap", ["reference": frame.observation, "x": tap.x, "y": tap.y], from: frame)
        }
        for label in labels {
            current = try wait(label, from: current)
            completed += 1
        }
    }

    private func wait(_ label: String, from frame: BatchFrame) throws -> BatchFrame {
        var current = frame
        let cutoff = now() + 3
        for attempt in 0...4 {
            guard now() < cutoff else { break }
            let matches = current.elements.filter { $0.label == label && $0.rect != nil }
            // A wait has no target. Equivalent AX paths at the same visible location
            // are one piece of evidence, never a license to touch either reference.
            if let match = matches.first {
                guard matches.allSatisfy({ $0.rect == match.rect && $0.role == match.role })
                else { throw IPhoneUseError("batch_ambiguous", "Several labels match") }
                if current.stable { return current }
            }
            guard attempt < 4 else { break }
            current = try refresh(after: current, before: cutoff)
        }
        throw IPhoneUseError("batch_wait_timeout", "Expected a unique visible label")
    }
}

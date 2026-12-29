import Foundation

enum TaskReadPurpose { case current, searchResult, decision, openingBody, reviewImage }

extension TaskExecution {
    func inspect(_ id: String) throws -> TaskPage {
        try check()
        let fields: TaskReply = ["reference": id, "includeTaskFrame": true, "includeObservation": true]
        let reply = try request("batch-inspect", fields)
        guard reply["ok"] as? Bool == true, let result = reply["result"] as? TaskReply else {
            throw Self.failure(reply)
        }
        latest = ["ok": true, "result": result]
        return try accept(reply["taskFrame"], result: result, expected: id, previous: nil)
    }

    func initialObservation() throws -> TaskPage {
        let first = try observeAfter(nil, allowReadback: false)
        guard controller?.start?.fromHome == true,
              first.frame.permitsReadback(in: "com.apple.springboard", afterRefusal: false) else { return first }
        return try refresh(first)
    }

    func start(_ initial: TaskPage) throws -> TaskPage {
        guard !initial.frame.interrupted else { throw Self.noScope }
        guard let app = plan.app, app != initial.frame.bundle else { return initial }
        let opened = try send("task-open", ["app": app], from: initial)
        guard let bundle = lastFacts["bundleId"] as? String else { throw Self.noScope }
        let page = try destination(of: opened, from: initial, expected: bundle)
        lastInputUnresolved = false
        return page
    }

    func validate(_ page: TaskPage) throws {
        guard page === current, !page.frame.interrupted, let scope,
              page.frame.visual ? page.frame.visualLease == lease : scope == page.frame.bundle else {
            throw Self.noScope
        }
    }

    func full(_ page: TaskPage) throws -> TaskPage {
        try validate(page)
        guard page.frame.visual || page.frame.visualReview == true else { return page }
        return try refresh(page)
    }

    func refresh(_ page: TaskPage, for purpose: TaskReadPurpose = .current) throws -> TaskPage {
        try check()
        guard page === current else { throw Self.noFrame }
        archivePrevious()
        current = nil
        latest = nil
        return try observeAfter(page, for: purpose)
    }

    /// Also used after a positive pre-dispatch refusal with no replacement
    /// observation. The previous frame supplies display identity only.
    func observeAfter(_ page: TaskPage?, allowReadback: Bool = true,
                      for purpose: TaskReadPurpose = .current) throws -> TaskPage {
        let next = try readPage(after: page, for: purpose)
        if let reply = latest, let loss = controlLoss("observe", reply: reply, source: nil) {
            return try restoreControl(after: next, reply: reply, loss: loss)
        }
        if allowReadback, controller != nil, next.frame.permitsReadback(in: scope, afterRefusal: false) {
            // Reacquire a root once, without invoking the preceding action.
            archivePrevious()
            current = nil
            latest = nil
            return try observeAfter(next, allowReadback: false)
        }
        if scope != nil { try validate(next) }
        return next
    }

    func readPage(after page: TaskPage?, recovery requestID: String? = nil,
                  for purpose: TaskReadPurpose = .current) throws -> TaskPage {
        try check()
        var fields: TaskReply = ["includeTaskFrame": true]
        if requestID == nil, page?.delegated == true, controller?.standalone == true {
            if purpose == .openingBody {
                fields["openingReadingLease"] = lease
                fields["openingObservation"] = page?.frame.observation
            }
            if purpose == .decision {
                fields["taskDecisionFrame"] = true
                if page?.frame.visualReview == true { fields["taskChoiceControls"] = true }
            }
            if purpose == .reviewImage {
                fields["taskReviewLease"] = lease
                fields["reviewObservation"] = page?.frame.observation
            }
            if purpose == .searchResult, page?.frame.preview != nil { fields["taskSearchResult"] = true }
        }
        if let requestID {
            fields["restoreTaskControl"] = requestID
            fields["reference"] = page?.frame.observation
            archivePrevious()
            current = nil
            latest = nil
        }
        var reply = try request("observe", fields)
        let projection = reply.removeValue(forKey: "taskFrame")
        latest = reply
        record("observe", reply)
        guard reply["ok"] as? Bool == true, let result = reply["result"] as? TaskReply,
              let ref = result["observation"] as? String else { throw Self.failure(reply) }
        return try accept(projection, result: result, expected: ref, previous: page)
    }

    func send(_ operation: String, _ args: TaskReply, from page: TaskPage) throws -> TaskPage {
        try check()
        guard page === current, !lastInputUnresolved else { throw Self.noFrame }
        if operation != "task-open" { try validate(page) }
        var fields = args
        fields["reference"] = args["reference"] ?? page.frame.observation
        fields["includeTaskFrame"] = true
        if operation == "tap", controller?.entry == .delegated { fields["taskNavigationReceipt"] = true }
        archivePrevious()
        latest = nil
        current = nil
        lastInputUnresolved = true
        var reply = try request(operation, fields)
        let projection = reply.removeValue(forKey: "taskFrame")
        latest = reply["observation"] as? TaskReply
        lastFacts = reply["result"] as? TaskReply ?? [:]
        record(operation, reply)
        if atActionLimit, reply["outcome"] as? String == "not_dispatched", operation != "task-open",
           let controller, controller.entry == .delegated, controller.standalone, !page.frame.hasKeys {
            memory.collect(page, vision: page.availableVision, terms: [])
            controller.preserve(page, anchor: true)
        }
        return try receiveAction(operation, reply: reply, projection: projection, from: page)
    }

    private func receiveAction(_ operation: String, reply: TaskReply, projection: Any?,
                               from page: TaskPage) throws -> TaskPage {
        let loss = controlLoss(operation, reply: reply, source: page.frame.observation)
        if reply["outcome"] as? String == "not_dispatched" {
            guard !hasInputEvidence || refusedBeforeClipboardWrite(operation, reply: reply, from: page) else {
                throw Self.failure(reply)
            }
            // A declined restore is not permission to act with the previous
            // clipboard transaction still pending.
            lastInputUnresolved = operation == "text-finish"
            if loss == .refused {
                _ = try restoreControl(after: page, reply: reply, loss: .refused)
            } else {
                try readRefusal(reply, after: page)
            }
            throw Self.failure(reply)
        }
        if lastFacts["controlAvailable"] as? Bool == false, loss == nil { throw Self.failure(reply) }
        try checkDispatch(reply, operation: operation, source: page.frame.observation)
        releasedTap = nil
        if projection == nil, canRecoverCapture(after: operation) {
            // Keep the original input receipt and uncertainty. Only the
            // existing action-specific check can establish the outcome.
            return try observeAfter(page, allowReadback: false)
        }
        guard latest?["ok"] as? Bool == true, let result = latest?["result"] as? TaskReply,
              let ref = lastFacts["afterObservationID"] as? String else { throw Self.noFrame }
        let next = try accept(projection, result: result, expected: ref, previous: page)
        if let loss, loss != .finishPaste { return try restoreControl(after: next, reply: reply, loss: loss) }
        if operation != "task-open" {
            // A missing application tree is a read failure, not a reason to
            // rerun the action. Allow one full read on the same display.
            if next.frame.bundle == nil, !next.frame.visual, !next.frame.interrupted, next.frame.partial {
                return try refresh(next)
            }
            try validate(next)
        }
        return next
    }

    private var hasInputEvidence: Bool {
        let queued = ["focusTapQueued", "keyboardReleaseQueued", "contactReleaseQueued", "writeUncertain",
                      "editingShortcutQueued", "pasteShortcutQueued"]
        return queued.contains { lastFacts[$0] as? Bool == true } || lastFacts["pasteboard"] != nil
            || lastFacts["cleanup"] != nil
            || (lastFacts["charactersQueued"] as? Int ?? 0) > 0 || lastFacts["transportStatus"] != nil
    }

    // A failure to read the generation or the optional backup precedes
    // any SET. This only classifies an explicit non-dispatch.
    // It does not grant a retry, a new target or a continuation ticket.
    private func refusedBeforeClipboardWrite(_ operation: String, reply: TaskReply, from page: TaskPage) -> Bool {
        guard operation == "type", reply["ok"] as? Bool == false,
              (reply["error"] as? TaskReply)?["code"] as? String == "native_pasteboard_unavailable",
              lastFacts["sourceObservationID"] as? String == page.frame.observation,
              let info = lastFacts["pasteboard"] as? TaskReply,
              info["method"] as? String == "apple-pasteboard-hid-paste",
              let phase = info["preparationPhase"] as? String,
              ["snapshot_before_write", "read_original"].contains(phase),
              info["restorePending"] as? Bool == false, info["writeUncertain"] as? Bool == false,
              info["ownershipConfirmed"] as? Bool == false,
              info["transactionID"] == nil, info["sourceObservationID"] == nil else { return false }
        let effects = ["transportStatus", "cleanup", "afterObservationID", "charactersQueued", "writeUncertain",
                       "keyboardReleaseQueued", "contactReleaseQueued", "editingShortcutQueued", "pasteShortcutQueued"]
        return !effects.contains { lastFacts[$0] != nil } && lastFacts["focusTapQueued"] as? Bool != true
    }

    private func readRefusal(_ reply: TaskReply, after page: TaskPage) throws {
        let canRead = controller != nil && scope != nil &&
            (controller?.entry == .delegated || Self.canReobserve(Self.failure(reply)))
            && lastFacts["sourceObservationID"] as? String == page.frame.observation
            && lastFacts["controlAvailable"] as? Bool == true && lastFacts["sessionClosing"] as? Bool == false
        if let ref = lastFacts["rejectedObservationID"] as? String, ref != page.frame.observation {
            guard let result = try? inspect(ref) else { return }
            guard result.frame.display == page.frame.display, result.frame.screen == page.frame.screen else {
                current = nil
                return
            }
            guard canRead, result.frame.permitsReadback(in: scope, afterRefusal: true) else { return }
            _ = try refresh(result)
        } else if canRead {
            _ = try observeAfter(page)
        }
    }

    private func checkDispatch(_ reply: TaskReply, operation: String, source: String) throws {
        let dispatch = DeviceDispatch(reply, facts: lastFacts)
        switch operation {
        case "task-open": guard dispatch == .completed else { throw Self.failure(reply) }
        case "text-finish":
            guard dispatch == .completed, lastFacts["pasteboardRestoreAcknowledged"] as? Bool == true else {
                throw Self.failure(reply)
            }
        default:
            guard dispatch == .sentUnconfirmed || dispatch == .completed,
                  lastFacts["sourceObservationID"] as? String == source else { throw Self.failure(reply) }
        }
    }

    private func accept(_ raw: Any?, result: TaskReply, expected: String, previous: TaskPage?) throws -> TaskPage {
        guard let projection = raw as? TaskReply, result["observation"] as? String == expected,
              let frame = try? JSONDecoder().decode(TaskFrame.self, from: jsonData(projection)),
              frame.observation == expected, observations.insert(expected).inserted else { throw Self.noFrame }
        if let old = previous?.frame {
            guard old.display == frame.display, old.screen.matches(frame.screen),
                  !frame.visual || old.acceptsReading(frame, lease: lease) else { throw Self.noScope }
        } else if frame.visual { throw Self.noFrame }
        let page = TaskPage(frame, result: result, controller: controller, reader: reader)
        current = page
        return page
    }

    private func record(_ operation: String, _ response: TaskReply) {
        let facts = response["result"] as? TaskReply ?? [:]
        var item: TaskReply = ["op": operation == "task-open" ? "open" : operation]
        for key in ["id", "ok", "outcome", "requiresObservation", "error"] { item[key] = response[key] }
        for key in ["sourceObservationID", "afterObservationID", "rejectedObservationID", "observation", "recovery",
                    "pasteboard", "transactionID", "pasteboardRestoreAcknowledged", "transportStatus", "focusTapQueued",
                    "writeUncertain", "keyboardReleaseQueued", "contactReleaseQueued", "charactersQueued", "bundleId",
                    "taskControlLoss", "taskControlRecovery"] {
            item[key] = facts[key]
        }
        trace.append(item)
        receipts.append(response)
    }

    private func archivePrevious() {
        // The last page is already saved by the outer receipt. Archive an
        // intermediate page only when a new request may evict it.
        guard let evidence, var previous = receipts.last, previous["artifacts"] == nil else { return }
        previous["artifacts"] = EvidenceArchive.taskFrame(previous, directory: evidence, errors: &archiveErrors)
        receipts[receipts.count - 1] = previous
    }

    private static func failure(_ reply: TaskReply) -> IPhoneUseError {
        let error = reply["error"] as? TaskReply
        return IPhoneUseError(error?["code"] as? String ?? "task_dispatch_failed",
                              error?["message"] as? String ?? "Inspect the latest receipt before any new input")
    }
}

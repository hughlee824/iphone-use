import Foundation

/// Shared classification at both ends of the private task protocol. Never
/// translate an interrupted report into a refusal or a successful gesture.
enum TaskControlLoss: String {
    case refused, released, observed, launched, restored, finishPaste

    init?(_ operation: String, reply: TaskReply, facts: TaskReply) {
        guard facts["controlAvailable"] as? Bool == false, facts["sessionClosing"] as? Bool != true,
              facts["controlErrorCode"] as? String == "native_hid_disconnected",
              facts["hidState"] as? String == "disconnected" else { return nil }
        if operation == "observe", reply["ok"] as? Bool == true { self = .observed; return }
        let dispatch = DeviceDispatch(reply, facts: facts)
        if dispatch == .completed {
            guard let kind = Self.completed(operation, facts: facts) else { return nil }
            self = kind
            return
        }
        guard reply["ok"] as? Bool == false, ["tap", "swipe", "type", "press"].contains(operation),
              let code = (reply["error"] as? TaskReply)?["code"] as? String else { return nil }
        if reply["outcome"] as? String == "not_dispatched" {
            guard Self.refusedBeforeInput(code, facts) else { return nil }
            self = .refused
            return
        }
        guard dispatch == .sentUnconfirmed, facts["cleanup"] == nil,
              facts["focusTapQueued"] as? Bool != true, facts["writeUncertain"] as? Bool != true,
              facts[operation == "tap" || operation == "swipe"
                  ? "contactReleaseQueued" : "keyboardReleaseQueued"] as? Bool == true else { return nil }
        if facts["pasteboard"] != nil {
            guard operation == "type", facts["pasteShortcutQueued"] as? Bool == true else { return nil }
            let paste = facts["pasteboard"] as? TaskReply ?? [:]
            self = KeyboardPasteReceipt.replacesOriginal(paste) ? .released : .finishPaste
        } else {
            self = .released
        }
    }

    private static func completed(_ operation: String, facts: TaskReply) -> Self? {
        if operation == "text-finish", facts["pasteboardRestoreAcknowledged"] as? Bool == true {
            return .restored
        }
        guard operation == "open" || operation == "task-open",
              facts["transportStatus"] as? String == "acknowledged" else { return nil }
        return .launched
    }

    private static func refusedBeforeInput(_ code: String, _ facts: TaskReply) -> Bool {
        guard code == "native_control_unavailable" || code == "native_hid_disconnected"
                || (code == "native_hid_inventory_failed" && facts["phase"] as? String == "touch_surface_lookup")
        else { return false }
        let effects = ["transportStatus", "pasteboard", "cleanup", "rejectedObservationID", "afterObservationID",
                       "charactersQueued", "writeUncertain", "keyboardReleaseQueued", "contactReleaseQueued",
                       "editingShortcutQueued", "pasteShortcutQueued"]
        return facts["focusTapQueued"] as? Bool != true && !effects.contains { facts[$0] != nil }
    }

    func matches(current: String, source: String?, facts: TaskReply) -> Bool {
        switch self {
        case .observed: return facts["observation"] as? String == current
        case .refused:
            return source == current && (facts["sourceObservationID"] == nil
                || facts["sourceObservationID"] as? String == source)
        case .released, .finishPaste:
            return source != nil && source != current && facts["sourceObservationID"] as? String == source
                && facts["afterObservationID"] as? String == current
        case .launched, .restored: return facts["afterObservationID"] as? String == current
        }
    }
}

extension TaskExecution {
    func controlLoss(_ operation: String, reply: TaskReply, source: String?) -> TaskControlLoss? {
        guard controller?.standalone == true, controller?.entry == .delegated, !controlRecoveryAttempted,
              let facts = reply["result"] as? TaskReply, let kind = facts["taskControlLoss"] as? String,
              let loss = TaskControlLoss(operation, reply: reply, facts: facts), kind == loss.rawValue,
              let current = loss == .refused ? source
                : facts[loss == .observed ? "observation" : "afterObservationID"] as? String,
              loss.matches(current: current, source: source, facts: facts) else { return nil }
        return loss
    }

    /// This request can only observe. A sent input remains unresolved
    /// until the caller verifies the intended effect on the live page.
    func restoreControl(after previous: TaskPage, reply: TaskReply, loss: TaskControlLoss) throws -> TaskPage {
        guard !controlRecoveryAttempted, let requestID = reply["id"] as? String, !requestID.isEmpty,
              reply["session"] as? String == session, !previous.frame.interrupted,
              previous.frame.visual || scope == nil || previous.frame.bundle == scope else {
            throw NativeHIDRecovery.unavailable
        }
        controlRecoveryAttempted = true
        let page = try readPage(after: previous, recovery: requestID)
        guard latest?["session"] as? String == session, let result = latest?["result"] as? TaskReply,
              result["controlAvailable"] as? Bool != false,
              let facts = result["taskControlRecovery"] as? TaskReply,
              facts["interruptedRequest"] as? String == requestID, facts["replaced"] as? Bool == true,
              facts["surfaceMatched"] as? Bool == true, facts["inputReportsSent"] as? Int == 0,
              !page.frame.visual, !page.frame.interrupted, !page.frame.partial,
              let bundle = page.frame.bundle, bundle == (scope ?? previous.frame.bundle) else {
            current = nil
            throw NativeHIDRecovery.unavailable
        }
        page.controlRestoredAfter = loss
        return page
    }
}

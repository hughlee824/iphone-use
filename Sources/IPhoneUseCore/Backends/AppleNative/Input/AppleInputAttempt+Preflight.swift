import Foundation
import IPhoneUseRunnerSupport

extension AppleInputAttempt {
    func prepareTouchSurface() throws {
        do {
            try hid.prepare(displayUniqueID: target.context["displayUniqueID"] as? String)
        } catch let error as TransportError {
            // Only the read-only connectedServices request could have been sent here.
            // Never apply this classification to a report, registration or release.
            throw ActionFailure(
                code: "native_hid_inventory_failed", description: "Touch surface lookup failed: \(error)",
                possiblyExecuted: false, requiresObservation: false,
                result: ["phase": "touch_surface_lookup"])
        }
    }

    func preflight(stage: String) throws -> [String: Any] {
        let budget = try timing.captureBudget(now: ProcessInfo.processInfo.systemUptime)
        inputBudget = budget
        let start = inputFrames.reads, countBefore = preInputChecks.count
        defer {
            let reads = inputFrames.reads
            if reads.attempts > start.attempts {
                if preInputChecks.count == countBefore {
                    preInputChecks.append(["stage": stage])
                }
                reads.record(in: &preInputChecks[preInputChecks.count - 1], since: start)
            }
        }
        if validatesTextResponder { return try confirmTextFocus(stage: stage, budget: budget) }
        let deadline = budget.requestDeadline
        let phaseStarted = ProcessInfo.processInfo.systemUptime
        let focusedFrame = try attachmentFrame(stage: stage, budget: budget)
        var homeCaptureID: String?
        let (value, count) = try NativeInputPreflight.check(
            guard: requireVisualGuard(),
            displayID: target.context["displayID"] as? UInt64, displayRotation: rotation,
            displayUniqueID: target.context["displayUniqueID"] as? String,
            captureSource: target.context["captureSource"] as? String,
            deadline: deadline,
            maximumCaptures: 1, fieldGuard: attachment?.fieldGuard ?? (keyboardAction ? target.textFieldGuard : nil),
            caretGuard: keyboardAction ? target.textCaretGuard : nil, budget: budget,
            gestureValidation: try target.gesture.map {
                try NativeGestureValidation(action: action, gesture: $0)
            },
            startedAt: phaseStarted, record: { sample in
                var sample = sample; sample["stage"] = stage
                if let homeCaptureID { sample["captureID"] = homeCaptureID }
                if attachment != nil { sample["sameTextResponderConfirmed"] = true }
                preInputChecks.append(sample)
            },
            capture: {
                try backend.checkInputAvailability(budget: budget)
                let frame = try focusedFrame ?? captureInputFrame(budget)
                if homeAction { homeCaptureID = frame.metadata["captureID"] as? String }
                backend.diagnosticGuardFrame?(frame.screenshot)
                return frame
            })
        captures += count
        return value.result
    }
}

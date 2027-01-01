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
        // The default path binds the active device/display only. Neither the
        // input method nor a task hint can opt the caller into a pixel check.
        guard let visualGuard else {
            return try inputFrames.gestureDisplay(target.context, kind: action.kind, budget: budget,
                                                  native: checkEditorDisplay)
        }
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
        let phaseStarted = ProcessInfo.processInfo.systemUptime
        let value = try NativeInputPreflight.check(
            guard: visualGuard,
            displayID: target.context["displayID"] as? UInt64, displayRotation: rotation,
            displayUniqueID: target.context["displayUniqueID"] as? String,
            captureSource: target.context["captureSource"] as? String,
            deadline: budget.requestDeadline,
            fieldGuard: target.textFieldGuard,
            caretGuard: keyboardAction ? target.textCaretGuard : nil, budget: budget,
            gestureValidation: target.gesture.map { _ in NativeGestureValidation(action: action) },
            startedAt: phaseStarted, record: { sample in
                var sample = sample
                sample["stage"] = stage
                preInputChecks.append(sample)
            },
            capture: {
                try backend.checkInputAvailability(budget: budget)
                let frame = try inputFrames.capture(budget: budget) { try backend.capture(budget: budget) }
                backend.diagnosticGuardFrame?(frame.screenshot)
                return frame
            })
        captures += 1
        return value.result
    }
}

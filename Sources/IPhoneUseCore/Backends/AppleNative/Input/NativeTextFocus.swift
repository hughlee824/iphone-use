import Foundation
import IPhoneUseRunnerSupport

extension AppleInputAttempt {
    func run(onInputStarted: @escaping () -> Void) throws -> [String: Any] {
        do {
            var facts = try perform(onInputStarted: onInputStarted)
            if let keyboardSession {
                facts["inputSource"] = keyboardSession.finish(canSend: hid.isAvailable)
            }
            return facts
        } catch {
            let failure = (error as? ActionFailure).map(inputFrames.checkedRejection)
            guard keyboardSession != nil || focusTapQueued || (failure != nil && inputFrames.reads.attempts > 0) else {
                throw failure ?? error
            }
            var facts = failure?.result ?? [:]
            if let keyboardSession {
                // Candidate exhaustion leaves text unresolved but has no
                // outstanding key. Restoring the layout never replays text.
                let released = failure?.code == "native_ime_selection"
                    && facts["keyboardReleaseQueued"] as? Bool == true
                let safeToSwitch = hid.isAvailable && (failure?.possiblyExecuted != true || released)
                facts["inputSource"] = keyboardSession.finish(canSend: safeToSwitch)
            }
            inputFrames.reads.record(in: &facts)
            if focusTapQueued { facts["focusTapQueued"] = true }
            throw ActionFailure(code: failure?.code ?? (error as? IPhoneUseError)?.code ?? "native_input_uncertain",
                                description: String(describing: error),
                                possiblyExecuted: focusTapQueued || failure?.possiblyExecuted == true,
                                requiresObservation: focusTapQueued || failure?.requiresObservation == true,
                                result: facts, rejectedCapture: failure?.rejectedCapture)
        }
    }

    // An element-addressed edit can require one tap to place the caret.
    // Explicit tap/point commands never enter this path, even over a focused field.
    func placeFocus(_ point: CGPoint, onInputStarted: @escaping () -> Void) throws {
        let mapped = try NativeCoordinateMapper.map(point, screen: screenContext.screen, rotation: rotation)
        let budget = NativeCaptureBudget(requestDeadline: timing.dispatchDeadline)
        try prepareTouchSurface()
        try backend.checkInputAvailability(budget: budget)
        _ = try inputFrames.gestureDisplay(target.context, kind: "tap", budget: budget, native: checkEditorDisplay)
        _ = try hid.tap(mapped, onContact: onInputStarted) { try self.backend.checkInputCanContinue() }
        focusTapQueued = true
    }
}

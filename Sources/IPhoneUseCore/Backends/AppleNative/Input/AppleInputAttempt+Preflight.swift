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
        usesGestureDisplay = backend.adaptiveExecution && (swipe != nil && target.delegatedSwipe || currentTaskTap)
        if usesGestureDisplay { return try bindGestureDisplay(stage: stage, budget: budget) }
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
        var tapRecheck: [String: Any]?
        let (value, count) = try NativeInputPreflight.check(
            guard: requireVisualGuard(),
            displayID: target.context["displayID"] as? UInt64, displayRotation: rotation,
            displayUniqueID: target.context["displayUniqueID"] as? String,
            captureSource: target.context["captureSource"] as? String,
            deadline: deadline,
            maximumCaptures: 1, fieldGuard: attachment?.fieldGuard ?? (keyboardAction ? target.textFieldGuard : nil),
            caretGuard: keyboardAction ? target.textCaretGuard : nil, budget: budget,
            gestureValidation: try target.gesture.map {
                try NativeGestureValidation(action: action, gesture: $0, tapSource: target.tapSource,
                    verifiedReading: backend.adaptiveExecution && target.readingSurface,
                    gallery: backend.adaptiveExecution ? target.gallerySurface : nil) { point in
                    self.confirmTapButton(point, budget: budget, diagnostics: &tapRecheck)
                }
            },
            startedAt: phaseStarted, record: { sample in
                var sample = sample; sample["stage"] = stage
                sample["tapRecheck"] = tapRecheck
                if attachment != nil { sample["sameTextResponderConfirmed"] = true }
                preInputChecks.append(sample)
            },
            capture: {
                try backend.checkInputAvailability(budget: budget)
                let frame = try focusedFrame ?? captureInputFrame(budget)
                backend.diagnosticGuardFrame?(frame.screenshot)
                return frame
            })
        captures += count
        var result = value.result
        result["tapRecheck"] = tapRecheck
        return result
    }

    private var currentTaskTap: Bool {
        guard target.delegatedTap, action.kind == "tap", target.gesture != nil,
              let start = target.context["captureStartedUptime"] as? Double else { return false }
        // A slow setup can outlive the task observation. In that case use
        // the ordinary preflight, never an old display or preview lease.
        return (0...TaskPage.refreshInterval).contains(ProcessInfo.processInfo.systemUptime - start)
    }

    private func bindGestureDisplay(stage: String, budget: NativeCaptureBudget) throws -> [String: Any] {
        let display = NativeInputFrames.displayCheck(backend: backend, context: screenContext, source: target.context)
        let facts = try inputFrames.gestureDisplay(target.context, kind: action.kind, budget: budget, native: display)
        preInputChecks.append(["stage": stage, "screenGuard": facts, "inTime": true,
                               "captureSource": target.context["captureSource"] ?? "unknown"])
        return facts
    }

    private func confirmTapButton(_ point: CGPoint, budget: NativeCaptureBudget,
                                  diagnostics: inout [String: Any]?) -> Bool {
        let start = ProcessInfo.processInfo.systemUptime
        guard let source = target.tapSource, let button = NativeTapButton(source, point: point),
            let reader = backend.axpReader, let device = backend.cli?.device,
            let displayID = target.context["displayID"] as? UInt64, start < budget.deadline
        else {
            diagnostics = ["matched": false, "reason": "unavailable"]
            return false
        }
        let reply = try? reader.readTapPoint(device: device, point: point) {
            self.backend.cancellation.isCancelled || ProcessInfo.processInfo.systemUptime >= budget.deadline
        }
        let sameButton = reply.map {
            button.matches($0, device: device, displayID: displayID,
                           uniqueID: target.context["displayUniqueID"] as? String, screen: screenContext.screen.cgRect)
        } ?? false
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        // A slow attribute reply cannot refresh an old hit, even on the screenshot path.
        let matched = sameButton && elapsed <= 0.5
        let reason = sameButton ? (matched ? "same_button" : "expired") : (reply == nil ? "read_failed" : "changed")
        diagnostics = ["matched": matched, "reason": reason, "elapsedMs": elapsed * 1000]
        return matched
    }
}

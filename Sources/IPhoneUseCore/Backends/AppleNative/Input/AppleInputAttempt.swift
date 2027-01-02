import IPhoneUseRunnerSupport
import Foundation
import CoreGraphics
import AppleNativeBridge

// One request on the host's existing device work queue. No asynchronous work is added.
final class AppleInputAttempt {
    let backend: AppleDeviceBackend
    let action: DeviceAction
    let target: ObservedTarget
    private(set) var textInput: NativeTextInput?
    let hid: NativeHIDAdapter
    let screenContext: ScreenContext
    let inputFrames: NativeInputFrames
    let visualGuard: ScreenGuard?
    let rotation: String
    let swipe: NativeSwipePlan?
    let pinch: NativePinchPlan?
    var timing: NativeInputTiming
    var keyboardAction: Bool { action.kind == "type" || pressing }
    var pressing: Bool { action.kind == "press" }
    lazy var checkEditorDisplay = NativeInputFrames.displayCheck(
        backend: backend, context: screenContext, source: target.context)
    var captures = 0
    var preInputChecks: [[String: Any]] = []
    var inputBudget: NativeCaptureBudget?
    var keyboardSession: NativeKeyboardSession?
    lazy var transaction = KeyboardTransaction()
    var keyboardEditor: NativeTextResponder?
    var textDeadline: TimeInterval {
        timing.dispatchDeadline + TextInput.commandTimeout(for: "type", fields: action.fields) - 50
    }

    init(
        backend: AppleDeviceBackend, action: DeviceAction, target: ObservedTarget, textInput: NativeTextInput?
    ) throws {
        self.backend = backend; self.action = action; self.target = target; self.textInput = textInput
        let keyboardAction = action.kind == "type" || action.kind == "press"
        let hid = try backend.requireHID()
        let visualGuard = keyboardAction ? target.textGuard : target.gesture?.screenGuard
        guard target.context["deviceID"] as? String == backend.cli?.device,
            target.context["sessionGeneration"] as? String == backend.generation,
            let captured = target.context["captureStartedUptime"] as? Double,
            let screenContext = target.directGesture?.context ?? visualGuard?.context ?? target.keyboardContext
        else {
            throw ActionFailure(
                code: "stale_observation", description: "Observe this device/session again before input",
                possiblyExecuted: false, requiresObservation: true)
        }
        let timing = try NativeInputTiming(
            captured: captured, now: ProcessInfo.processInfo.systemUptime,
            policy: keyboardAction ? .keyboard : .coordinateGesture)
        guard let rotation = target.context["displayRotation"] as? String,
            ["rot0", "rot90", "rot180", "rot270"].contains(rotation),
            target.context["nativeRotation"] as? String == "rot0"
        else {
            throw IPhoneUseError(
                "native_orientation_unsupported",
                "Native HID requires a known orientation on a native-portrait display")
        }
        let swipe = action.kind == "swipe" ? try NativeSwipePlan(
            resolved: target.geometry!, rotation: rotation, reading: target.readingMotion
        ) : nil
        let pinch =
            action.kind == "pinch" ? try NativePinchPlan(resolved: target.geometry!, rotation: rotation) : nil
        self.hid = hid; self.visualGuard = visualGuard; self.screenContext = screenContext; self.timing = timing
        if keyboardAction && visualGuard == nil {
            inputFrames = NativeInputFrames()
        } else {
            inputFrames = try NativeInputFrames.prepare(
                backend: backend, context: screenContext, source: target.context,
                allowIdle: action.allowsIdlePreviewGuard)
        }
        self.rotation = rotation; self.swipe = swipe; self.pinch = pinch
    }

    func run(onInputStarted: @escaping () -> Void) throws -> [String: Any] {
        do {
            var facts = try perform(onInputStarted: onInputStarted)
            if keyboardAction { transaction.finish(keyboardSession, canSend: hid.isAvailable, facts: &facts) }
            return facts
        } catch {
            let failure = (error as? ActionFailure).map(inputFrames.checkedRejection)
            guard keyboardSession != nil || (failure != nil && inputFrames.reads.attempts > 0) else {
                throw failure ?? error
            }
            var facts = failure?.result ?? [:]
            if let keyboardSession {
                // Candidate exhaustion leaves text unresolved but has no
                // outstanding key. Restoring the layout never replays text.
                let released = failure?.code == "native_ime_selection"
                    && facts["keyboardReleaseQueued"] as? Bool == true
                let safeToSwitch = hid.isAvailable && (failure?.possiblyExecuted != true || released)
                transaction.finish(keyboardSession, canSend: safeToSwitch, facts: &facts)
            }
            inputFrames.reads.record(in: &facts)
            throw ActionFailure(code: failure?.code ?? (error as? IPhoneUseError)?.code ?? "native_input_uncertain",
                                description: String(describing: error),
                                possiblyExecuted: failure?.possiblyExecuted == true,
                                requiresObservation: failure?.requiresObservation == true,
                                result: facts, rejectedCapture: failure?.rejectedCapture)
        }
    }

    private func perform(onInputStarted: @escaping () -> Void) throws -> [String: Any] {
        var comparison: [String: Any]?
        if keyboardAction {
            let preparation = try backend.prepareText()
            transaction.preparationMs = preparation["keyboardPreparationMs"] as? Double
            transaction.registered = preparation["alreadyPrepared"] as? Bool == false && hid.registeredKeyboard != nil
            if let textInput, NativeTextInput.automatic(action.fields) {
                // An explicitly requested comparison belongs to the caller's
                // original field, before Control-Space can move its keyboard.
                if visualGuard != nil { comparison = try prepareDispatch(planning: true) }
                self.textInput = try transaction.time(.planning) { try planInput(fallback: textInput) }
            }
        } else {
            try prepareTouchSurface()
        }
        var check: [String: Any]
        if let comparison, textInput?.usesPasteboard != true {
            check = comparison
        } else {
            check = try prepareDispatch(compared: comparison != nil)
        }
        if case .retype(let anchor) = textInput, let text = action.fields["text"] as? String,
           try !replaceValue(text, anchor: anchor) {
            // Only a known pre-write capability miss can change transport.
            textInput = .pasteboard(text)
            check = try prepareDispatch(compared: true)
        }
        let send = { try self.dispatch(onInputStarted: onInputStarted) }
        let facts = try keyboardAction ? transaction.time(.dispatch, send) : send()
        return inputReceipt(facts, check: check)
    }

    private func inputReceipt(_ facts: [String: Any], check: [String: Any]) -> [String: Any] {
        var result = facts
        result["sourceObservationID"] = action.reference.observation
        result["inputTiming"] = timing.result
        result["displayRotation"] = rotation
        result["nativeRotation"] = target.context["nativeRotation"]
        if !keyboardAction {
            result["hidSurfaceID"] = hid.surface
            result["hidDisplayUniqueID"] = hid.surfaceDisplayUniqueID
        }
        if visualGuard != nil { result["screenGuard"] = check }
        result["dispatchBasis"] = visualGuard == nil ? "direct" : "requested_comparison"
        result["preInputCaptures"] = captures
        result["preInputChecks"] = preInputChecks
        inputFrames.reads.record(in: &result)
        if keyboardAction, let rect = action.textRegion {
            result["textFieldRect"] = [
                "x": rect.originX, "y": rect.originY, "width": rect.width, "height": rect.height
            ]
        }
        return result
    }

    private func prepareDispatch(compared: Bool = false, planning: Bool = false) throws -> [String: Any] {
        var check: [String: Any]
        do {
            let paste = !planning && textInput?.usesPasteboard == true
            if paste, case .pasteboard(let text) = textInput {
                if visualGuard != nil, !compared { _ = try preflight(stage: "before_clipboard") }
                try stageClipboard(text)
            }
            check = try preflight(stage: paste ? "after_clipboard" : "before_input")
            if paste { try backend.pasteboard?.validateForPaste() }
            try backend.checkInputAvailability(budget: inputBudget)
            if visualGuard != nil, let inputBudget { try inputFrames.verify(budget: inputBudget) }
            try timing.checkBeforeDispatch(now: ProcessInfo.processInfo.systemUptime)
        } catch let failure as ActionFailure {
            var result = failure.result ?? [:]
            result["inputTiming"] = timing.result
            result["preInputChecks"] = preInputChecks
            result["preInputCaptures"] = captures + (result["preInputCaptures"] as? Int ?? 0)
            if let state = backend.pasteboard?.preflightStatus { result["pasteboard"] = state }
            throw ActionFailure(
                code: failure.code, description: failure.description,
                possiblyExecuted: failure.possiblyExecuted,
                requiresObservation: failure.requiresObservation, result: result,
                rejectedCapture: failure.rejectedCapture)
        } catch {
            throw preflightFailure(error)
        }
        return check
    }

    private func prepareClipboard() throws -> NativeTextPasteboard {
        if let pasteboardError = backend.pasteboardError {
            throw IPhoneUseError("native_pasteboard_unavailable", pasteboardError)
        }
        if let board = backend.pasteboard {
            if !board.finished { return board }
            let next = board.nextTransaction()
            backend.pasteboard = next
            return next
        }
        if backend.pasteboardTransport == nil {
            guard let tunnel = backend.tunnel else {
                throw IPhoneUseError("native_pasteboard_unavailable", "Native tunnel is unavailable")
            }
            backend.pasteboardTransport = try AppleServiceTransport(
                tunnel: tunnel, service: "com.apple.coredevice.pasteboardservice")
        }
        guard let transport = backend.pasteboardTransport else { throw NativeInputFrames.stale }
        let board = NativeTextPasteboard(pasteboardIO: AppleTextPasteboardIO(
            transport: transport, cancellation: backend.cancellation), policy: .configured)
        backend.pasteboard = board
        return board
    }

    private func stageClipboard(_ text: String) throws {
        var controlError: Error?
        do {
            let board = try prepareClipboard()
            let budget = NativeCaptureBudget(requestDeadline: timing.dispatchDeadline)
            func checkControl() throws {
                do {
                    try backend.checkInputAvailability(budget: budget)
                    _ = try backend.requireHID()
                } catch { controlError = error; throw error }
            }
            try board.stage(text, sourceObservationID: action.reference.observation,
                            resolveAgain: action.taskSearchEdit, beforeWrite: {
                try checkControl()
                try self.checkEditorDisplay(budget)
            }, checkLifetime: checkControl)
        } catch {
            if let controlError { throw controlError }
            backend.pasteboardError = String(describing: error)
            throw ActionFailure(
                code: "native_pasteboard_unavailable",
                description: "Clipboard preparation failed; no paste shortcut was sent: \(error)",
                possiblyExecuted: false, requiresObservation: true,
                result: [
                    "pasteboard": backend.pasteboard?.status ?? [:],
                    "recovery": NativeRecovery.resolveError.result
                ])
        }
    }

    private func preflightFailure(_ error: Error) -> ActionFailure {
        if let failure = error as? IPhoneUseError,
            ["native_media_busy", "native_media_ownership_unknown", "native_media_unhealthy"].contains(
                failure.code) {
            return ActionFailure(
                code: failure.code, description: failure.description,
                possiblyExecuted: false, requiresObservation: false,
                result: [
                    "controlAvailable": false, "controlErrorCode": failure.code,
                    "controlError": failure.description, "recovery": NativeRecovery.resolveError.result
                ])
        }
        let code =
            (error as? IPhoneUseError)?.code == "input_preflight_timeout"
            ? "input_preflight_timeout" : "stale_observation"
        return ActionFailure(
            code: code, description: "Pre-input capture/guard/clipboard check failed: \(error)",
            possiblyExecuted: false, requiresObservation: true,
            result: [
                "pasteboard": backend.pasteboard?.status ?? [:], "preInputChecks": preInputChecks,
                "inputTiming": timing.result
            ])
    }
}

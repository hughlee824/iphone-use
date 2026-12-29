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
    var visualGuard: ScreenGuard?
    func requireVisualGuard() throws -> ScreenGuard {
        guard let visualGuard else { throw ScreenGuard.Failure.invalidGuard }
        return visualGuard
    }
    var attachment: NativeKeyboardAttachment?
    let rotation: String
    let swipe: NativeSwipePlan?
    let pinch: NativePinchPlan?
    var timing: NativeInputTiming
    var keyboardAction: Bool {
        action.kind == "type" || (action.kind == "press" && action.reference.node == nil)
    }
    var pressing: Bool { action.kind == "press" && action.reference.node == nil }
    var usesGestureDisplay = false
    var validatesTextResponder: Bool {
        action.textRegion == nil && (textInput != nil || target.textEditor != nil)
    }
    lazy var checkEditorDisplay = NativeInputFrames.displayCheck(
        backend: backend, context: screenContext, source: target.context)
    var registeredKeyboardDuringInput = false
    var focusTapQueued = false
    var editorContext: NativeEditorContext?
    var valueBeforeComposition: String?
    var selectionBeforeComposition: Range<Int>?
    var captures = 0
    var preInputChecks: [[String: Any]] = []
    var inputBudget: NativeCaptureBudget?

    init(
        backend: AppleDeviceBackend, action: DeviceAction, target: ObservedTarget, textInput: NativeTextInput?
    ) throws {
        self.backend = backend; self.action = action; self.target = target; self.textInput = textInput
        let keyboardAction = action.kind == "type" || (action.kind == "press" && action.reference.node == nil)
        let hid = try backend.requireHID()
        let visualGuard = keyboardAction ? target.textGuard : target.gesture?.screenGuard
        let needsEditor = action.isKeyboardTextEdit || action.searchSubmission
        let focusedContext = needsEditor && action.textRegion == nil ? target.focusedTextContext : nil
        guard target.context["deviceID"] as? String == backend.cli?.device,
            target.context["sessionGeneration"] as? String == backend.generation,
            let captured = target.context["captureStartedUptime"] as? Double,
            let screenContext = visualGuard?.context ?? focusedContext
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
        if let gesture = target.gesture { try gesture.validate(kind: action.kind) }
        let swipe = action.kind == "swipe" ? try NativeSwipePlan(
            gesture: target.gesture!, rotation: rotation, reading: target.readingMotion
        ) : nil
        let pinch =
            action.kind == "pinch" ? try NativePinchPlan(gesture: target.gesture!, rotation: rotation) : nil
        self.hid = hid; self.visualGuard = visualGuard; self.screenContext = screenContext; self.timing = timing
        if focusedContext != nil, target.textEditor != nil {
            inputFrames = NativeInputFrames()
        } else {
            inputFrames = try NativeInputFrames.prepare(
                backend: backend, context: screenContext, source: target.context,
                allowIdle: action.allowsIdlePreviewGuard)
        }
        self.rotation = rotation; self.swipe = swipe; self.pinch = pinch
    }

    func perform(onInputStarted: @escaping () -> Void) throws -> [String: Any] {
        if textInput != nil && validatesTextResponder { try prepareSemanticFocus(onInputStarted: onInputStarted) }
        try prepareControls()
        if let plan = keyboardTextPlan() { textInput = .composition(plan) }
        let check = try checkBeforeInput()
        do {
            return inputReceipt(try dispatch(onInputStarted: onInputStarted), check: check)
        } catch let failure as ActionFailure where check["tapRecheck"] != nil {
            throw ActionFailure(
                code: failure.code, description: failure.description, possiblyExecuted: failure.possiblyExecuted,
                requiresObservation: failure.requiresObservation,
                result: inputReceipt(failure.result ?? [:], check: check), rejectedCapture: failure.rejectedCapture)
        }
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
        if validatesTextResponder {
            result["textTargetValidation"] = check
            result["focusTapQueued"] = focusTapQueued
        } else { result["screenGuard"] = check }
        result["preInputCaptures"] = captures
        result["preInputChecks"] = preInputChecks
        inputFrames.reads.record(in: &result)
        if keyboardAction && !validatesTextResponder, let rect = visualGuard?.regions.first?.rect {
            result["textFieldRect"] = [
                "x": rect.originX, "y": rect.originY, "width": rect.width, "height": rect.height
            ]
        }
        return result
    }

    private func prepareControls() throws {
        if !keyboardAction {
            // Bind to the observed screen. Check its live geometry before dispatch.
            try prepareTouchSurface()
        }
        if keyboardAction {
            try prepareKeyboardForInput()
        }
    }
    private func checkBeforeInput() throws -> [String: Any] {
        var check: [String: Any]
        do {
            check = try preflight(
                stage: textInput?.usesPasteboard == true ? "before_clipboard" : "before_input")
            if case .pasteboard(let text) = textInput {
                if !validatesTextResponder, let inputBudget { try inputFrames.verify(budget: inputBudget) }
                let renew = focusedTaskSearch && canStartSearchPaste
                if let keys = try stageClipboard(text, search: renew) {
                    textInput = keys
                    check = try preflight(stage: "before_input")
                    try checkInputControl()
                    check["searchInputFallback"] = "unresolved_clipboard_before_write"
                } else {
                    check = try checkStagedPaste(renew: renew)
                }
            } else {
                try checkInputControl()
            }
            check = try finalInputCheck(check)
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

    private func stageClipboard(_ text: String, search: Bool) throws -> NativeTextInput? {
        var guardError: Error?
        do {
            let board = try prepareClipboard()
            try backend.cancellation.check()
            func checked(_ check: (NativeCaptureBudget) throws -> Void) throws {
                do {
                    guard let inputBudget else { throw NativeInputFrames.stale }
                    try backend.cancellation.check()
                    try check(inputBudget)
                } catch { guardError = error; throw error }
            }
            try board.stage(text, sourceObservationID: action.reference.observation,
                            resolveAgain: search, beforeWrite: {
                try checked(validatesTextResponder ? checkEditorDisplay : inputFrames.verify)
            }, checkLifetime: {
                try checked { budget in
                    // The final clipboard identity read can outlive the shared HID connection.
                    _ = try backend.requireHID()
                    if validatesTextResponder { return try budget.check() }
                    try inputFrames.checkLifetime(budget: budget)
                }
            })
            return nil
        } catch {
            if let guardError { throw guardError }
            // Pick a transport before dispatch. Never fall back from a
            // pending write, a manual paste, or an existing search value.
            if search, (action.expectedText ?? action.toolbarSearchText) == "",
               backend.pasteboard?.readingOriginal == true,
               (error as? IPhoneUseError)?.diagnostics["unresolvedFlavor"] as? Bool == true,
               let keys = try? NativeTextInput(text: text, mode: "insert", method: "keys") {
                return keys
            }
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

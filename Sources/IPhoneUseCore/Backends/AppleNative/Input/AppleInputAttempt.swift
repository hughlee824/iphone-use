import IPhoneUseRunnerSupport
import Foundation
import CoreGraphics
import AppleNativeBridge

// One request on the host's existing device work queue. No asynchronous work is added.
final class AppleInputAttempt {
    let backend: AppleDeviceBackend
    let action: DeviceAction
    let target: ObservedTarget
    let textInput: NativeTextInput?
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
    var homeAction: Bool { action.kind == "home" }
    private(set) var axReleaseBeforeHome: [String: Any]?
    var pressing: Bool { action.kind == "press" && action.reference.node == nil }
    var validatesTextResponder: Bool {
        action.textRegion == nil && (textInput != nil || target.textEditor != nil)
    }
    lazy var checkEditorDisplay = NativeInputFrames.displayCheck(
        backend: backend, context: screenContext, source: target.context)
    var registeredKeyboardDuringInput = false
    var focusTapQueued = false
    var editorContext: NativeEditorContext?
    var captures = 0
    var preInputChecks: [[String: Any]] = []
    var inputBudget: NativeCaptureBudget?

    init(
        backend: AppleDeviceBackend, action: DeviceAction, target: ObservedTarget, textInput: NativeTextInput?
    ) throws {
        self.backend = backend; self.action = action; self.target = target; self.textInput = textInput
        let keyboardAction = action.kind == "type" || (action.kind == "press" && action.reference.node == nil)
        let homeAction = action.kind == "home"
        let control = backend.controlStatus()
        guard control.available, let hid = backend.hid else {
            throw ActionFailure(
                code: "native_control_unavailable",
                description: control.message ?? "Native control is unavailable",
                possiblyExecuted: false, requiresObservation: false, result: control.result)
        }
        let visualGuard = (keyboardAction || homeAction) ? target.textGuard : target.gesture?.screenGuard
        let focusedContext = action.isKeyboardTextEdit && action.textRegion == nil ? target.focusedTextContext : nil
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
            policy: keyboardAction ? .keyboard : (homeAction ? .system : .coordinateGesture))
        guard let rotation = target.context["displayRotation"] as? String,
            ["rot0", "rot90", "rot180", "rot270"].contains(rotation),
            target.context["nativeRotation"] as? String == "rot0"
        else {
            throw IPhoneUseError(
                "native_orientation_unsupported",
                "Native HID requires a known orientation on a native-portrait display")
        }
        if let gesture = target.gesture { try gesture.validate(kind: action.kind) }
        let swipe =
            action.kind == "swipe" ? try NativeSwipePlan(gesture: target.gesture!, rotation: rotation) : nil
        let pinch =
            action.kind == "pinch" ? try NativePinchPlan(gesture: target.gesture!, rotation: rotation) : nil
        self.hid = hid; self.visualGuard = visualGuard; self.screenContext = screenContext; self.timing = timing
        if focusedContext != nil, target.textEditor != nil {
            inputFrames = NativeInputFrames()
        } else {
            inputFrames = try NativeInputFrames.prepare(
                backend: backend, context: screenContext, source: target.context,
                allowIdle: action.allowsIdlePreviewGuard, home: homeAction)
        }
        self.rotation = rotation; self.swipe = swipe; self.pinch = pinch
    }

    func perform(onInputStarted: @escaping () -> Void) throws -> [String: Any] {
        if textInput != nil && validatesTextResponder { try prepareSemanticFocus(onInputStarted: onInputStarted) }
        try prepareControls()
        // Release AX before the system suspends this app and before the last screen check,
        // so cleanup time cannot age an already validated guard.
        if homeAction, let released = try backend.axpReader?.releaseBeforeHome(), !released.isEmpty {
            axReleaseBeforeHome = released
        }
        let check = try checkBeforeInput()
        var result = try dispatch(onInputStarted: onInputStarted)
        if let axReleaseBeforeHome { result["axReleaseBeforeHome"] = axReleaseBeforeHome }
        result["sourceObservationID"] = action.reference.observation
        result["inputTiming"] = timing.result
        result["displayRotation"] = rotation
        result["nativeRotation"] = target.context["nativeRotation"]
        if !keyboardAction && !homeAction {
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
        if !keyboardAction && !homeAction {
            // Bind to the observed screen, then let the fresh screenshot preflight
            // reject a fold/rotation before dispatch. Never select by inventory order.
            try hid.prepare(displayUniqueID: target.context["displayUniqueID"] as? String)
        }
        if keyboardAction {
            try prepareKeyboardForInput()
        }
        if homeAction {
            if let failure = backend.axpReader?.homeReleaseFailure { throw failure }
            let screenGuard = try requireVisualGuard()
            try screenGuard.validate()
            guard screenGuard.regions.map(\.rect) == [screenGuard.context.screen] else {
                throw ScreenGuard.Failure.invalidGuard
            }
            if let buttonError = backend.buttonError {
                throw buttonError.rejection(code: "native_home_unavailable")
            }
            if backend.buttonTransport == nil {
                do {
                    backend.buttonTransport = try backend.makeButtonTransport(backend.tunnel)
                } catch {
                    let failure = NativeHomeServiceFailure(error)
                    backend.buttonError = failure // Never reopen a failed service in this session.
                    // Preserve the first request's public error code, including the generic bridge error.
                    throw failure.rejection(code: error is IPhoneUseError ? failure.cause : "backend_error")
                }
            }
        }
    }
    private func checkBeforeInput() throws -> [String: Any] {
        var check: [String: Any]
        do {
            check = try preflight(
                stage: textInput?.usesPasteboard == true ? "before_clipboard" : "before_input")
            if case .pasteboard(let text) = textInput {
                if !validatesTextResponder, let inputBudget { try inputFrames.verify(budget: inputBudget) }
                try stageClipboard(text)
                // A clipboard operation can trigger UI. Recheck against the same
                // source observation after staging; never replace the guard baseline.
                guard let clipboard = backend.pasteboard else { throw NativeInputFrames.stale }
                check = try clipboard.validateForPaste { try preflight(stage: "after_clipboard") }
            }
            try backend.cancellation.check()
            try backend.checkInputAvailability(budget: inputBudget)
            if !validatesTextResponder, let inputBudget { try inputFrames.verify(budget: inputBudget) }
            try timing.checkBeforeDispatch(now: ProcessInfo.processInfo.systemUptime)
        } catch let failure as ActionFailure {
            var result = failure.result ?? [:]
            result["inputTiming"] = timing.result
            result["preInputChecks"] = preInputChecks
            result["preInputCaptures"] = captures + (result["preInputCaptures"] as? Int ?? 0)
            if let pasteboard = backend.pasteboard { result["pasteboard"] = pasteboard.status }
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

    private func stageClipboard(_ text: String) throws {
        var guardError: Error?
        do {
            if let pasteboardError = backend.pasteboardError {
                throw IPhoneUseError("native_pasteboard_unavailable", pasteboardError)
            }
            if backend.pasteboard == nil {
                guard let tunnel = backend.tunnel else {
                    throw IPhoneUseError("native_pasteboard_unavailable", "Native tunnel is unavailable")
                }
                let transport = try AppleServiceTransport(
                    tunnel: tunnel, service: "com.apple.coredevice.pasteboardservice")
                backend.pasteboardTransport = transport
                backend.pasteboard = NativeTextPasteboard(
                    pasteboardIO: AppleTextPasteboardIO(
                        transport: transport, cancellation: backend.cancellation))
            }
            if backend.pasteboard?.restored == true, let transport = backend.pasteboardTransport {
                backend.pasteboard = NativeTextPasteboard(
                    pasteboardIO: AppleTextPasteboardIO(
                        transport: transport, cancellation: backend.cancellation))
            }
            try backend.cancellation.check()
            func checked(_ check: (NativeCaptureBudget) throws -> Void) throws {
                do {
                    guard let inputBudget else { throw NativeInputFrames.stale }
                    try backend.cancellation.check()
                    try check(inputBudget)
                } catch { guardError = error; throw error }
            }
            try backend.pasteboard!.stage(text, sourceObservationID: action.reference.observation, beforeWrite: {
                try checked(validatesTextResponder ? checkEditorDisplay : inputFrames.verify)
            }, checkLifetime: {
                try checked(validatesTextResponder ? { try $0.check() } : inputFrames.checkLifetime)
            })
        } catch {
            if let guardError { throw guardError }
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

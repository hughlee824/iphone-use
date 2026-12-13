import Foundation
import IPhoneUseRunnerSupport

extension AppleInputAttempt {
    private static let focusTapStage = "before_focus_tap"

    func run(onInputStarted: @escaping () -> Void) throws -> [String: Any] {
        do { return try perform(onInputStarted: onInputStarted) } catch {
            let failure = (error as? ActionFailure).map(inputFrames.checkedRejection)
            let checkedFocusTap = preInputChecks.first?["stage"] as? String == Self.focusTapStage
            guard focusTapQueued || axReleaseBeforeHome != nil
                || (failure != nil && (inputFrames.reads.attempts > 0 || checkedFocusTap))
            else {
                throw failure ?? error
            }
            var facts = failure?.result ?? [:]
            inputFrames.reads.record(in: &facts)
            if checkedFocusTap { facts["preInputChecks"] = preInputChecks }
            if focusTapQueued { facts["focusTapQueued"] = true }
            if let axReleaseBeforeHome { facts["axReleaseBeforeHome"] = axReleaseBeforeHome }
            throw ActionFailure(code: failure?.code ?? (error as? IPhoneUseError)?.code ?? "native_input_uncertain",
                                description: String(describing: error),
                                possiblyExecuted: focusTapQueued || failure?.possiblyExecuted == true,
                                requiresObservation: focusTapQueued || failure?.requiresObservation == true,
                                result: facts, rejectedCapture: failure?.rejectedCapture)
        }
    }

    // The initial point is used only to request focus. Once focused, the editor may move.
    func prepareSemanticFocus(onInputStarted: @escaping () -> Void) throws {
        guard let editor = target.textEditor, let source = target.textSource else {
            throw focusFailure("Observe a unique, focused native text editor before typing")
        }
        if target.focusedTextContext != nil || editor.sameEditor(as: NativeTextResponder(source)) { return }
        guard let index = action.reference.node, source.nodes.indices.contains(index) else {
            throw focusFailure("The original observation does not identify the focused editor")
        }
        let selected = source.nodes[index]
        let rect = editor.field.cgRect
        guard selected.attributes["visible"] as? Bool == true, selected.enabled != false,
            screenContext.screen.cgRect.contains(rect) else {
            throw focusFailure("Observe a visible editor before requesting focus")
        }
        let point = editor.focusPoint
        let budget = NativeCaptureBudget(requestDeadline: timing.dispatchDeadline)
        try hid.prepare(displayUniqueID: target.context["displayUniqueID"] as? String)
        let frame = try textFocusFrame(budget: budget, hit: point)
        editorContext = NativeEditorContext(source: source, destination: editor)
        guard try needsFocusTap(editor, selected: selected, frame: frame) else { return }
        let mapped = try NativeCoordinateMapper.map(point, screen: screenContext.screen, rotation: rotation)
        try backend.checkInputAvailability(budget: budget)
        try inputFrames.verify(budget: budget)
        _ = try hid.tap(mapped, onContact: onInputStarted) { try self.backend.checkInputCanContinue() }
        // The pre-input check confirms this editor after any lazy keyboard registration.
        focusTapQueued = true
    }

    private func needsFocusTap(_ editor: NativeTextResponder, selected: AXNode,
                               frame: CapturedObservation) throws -> Bool {
        let focused = editor.hasVisibleFocus(in: frame, on: screenContext.screen)
        let comparison = editorContext?.compare(
            frame.nodes, collection: frame.metadata["axCollection"] as? [String: Any] ?? [:])
        var facts: [String: Any] = ["stage": Self.focusTapStage]
        facts["editorContext"] = comparison?.result
        defer { if comparison != nil { preInputChecks.append(facts) } }
        if !focused {
            guard let check = try editor.focusTapCheck(
                in: frame, selecting: selected, guard: requireVisualGuard(), context: screenContext,
                switchingFrom: editorContext
            ) else {
                throw focusFailure("The focus point no longer matches the observed editor", frame)
            }
            var image = check.result
            if check.diagnosticOnlyGlobal { image["validationScope"] = "native_editor_region" }
            facts["screenGuard"] = image
            guard check.accepted else {
                throw focusFailure("The screen or editor region changed before the focus tap", frame)
            }
        }
        guard comparison?.accepted != false else {
            throw focusFailure("The observed editor context changed before requesting focus", frame)
        }
        return !focused
    }

    func confirmTextFocus(stage: String, budget: NativeCaptureBudget) throws -> [String: Any] {
        // Registering a hardware keyboard can asynchronously hide the software keyboard and
        // change the responder. Require two independent matches before the first side effect.
        try budget.beginValidation(source: NativeCaptureBudget.focusSource)
        return try Self.checkEditorStages(stage, registered: registeredKeyboardDuringInput) {
            try self.checkEditorFocus(stage: $0, budget: budget)
        }
    }

    static func checkEditorStages<T>(_ stage: String, registered: Bool, check: (String) throws -> T) rethrows -> T {
        if registered && stage != "after_clipboard" { _ = try check("after_keyboard_registration") }
        return try check(stage)
    }

    private func checkEditorFocus(stage: String, budget: NativeCaptureBudget) throws -> [String: Any] {
        guard let editor = target.textEditor, let cli = backend.cli, let reader = backend.axpReader else {
            throw NativeInputFrames.stale
        }
        var checkedAt: Double?
        let payload = try NativeInputFrames.focusPayload({
            try reader.readFocus(device: cli.device, point: nil, frame: {
                try self.checkEditorDisplay(budget)
                checkedAt = ProcessInfo.processInfo.systemUptime
            }, cancelled: {
                self.backend.cancellation.isCancelled || ProcessInfo.processInfo.systemUptime >= budget.deadline
            })
        }, checkCancellation: {
            try self.backend.cancellation.check()
            try budget.check()
        })
        try budget.check()
        guard let checkedAt, let cutoff = payload["focusCheckUptime"] as? Double,
            cutoff >= checkedAt, cutoff <= ProcessInfo.processInfo.systemUptime,
            let snapshot = try? AXPSnapshot.decode(payload, device: cli.device) else {
            throw focusFailure("Cannot verify the current foreground editor")
        }
        let confirmed = editor.matchesFocus(snapshot, source: target.context, screen: screenContext.screen.cgRect)
        let comparison = editorContext?.compare(snapshot.nodes, collection: snapshot.collection)
        var facts: [String: Any] = ["stage": stage, "sameTextResponderConfirmed": confirmed,
                                    "validation": "foreground_text_responder"]
        facts["editorContext"] = comparison?.result
        preInputChecks.append(facts)
        guard confirmed else { throw focusFailure("The original editor no longer has confirmed keyboard focus") }
        guard comparison?.accepted != false else {
            throw focusFailure("The observed editor context changed before text input")
        }
        if stage != "after_keyboard_registration" { budget.focusCheckUptime = cutoff }
        return facts
    }

    private func textFocusFrame(budget: NativeCaptureBudget, hit point: CGPoint? = nil) throws -> CapturedObservation {
        try backend.checkInputAvailability(budget: budget)
        let frame = try keyboardFocusFrame(budget, hit: point)
        guard let display = target.context["displayID"] as? UInt64, frame.metadata["displayID"] as? UInt64 == display,
            frame.metadata["displayUniqueID"] as? String == target.context["displayUniqueID"] as? String,
            frame.metadata["captureSource"] as? String == target.context["captureSource"] as? String,
            frame.metadata["orientationResynchronized"] as? Bool != true,
            frame.metadata["displayRotation"] as? String == rotation,
            frame.metadata["nativeRotation"] as? String == "rot0",
            let raw = frame.metadata["screenContext"] as? [String: Any],
            screenContext.matches(try JSONDecoder().decode(ScreenContext.self, from: jsonData(raw))) else {
            throw focusFailure("Display context changed before text input", frame)
        }
        try budget.check()
        return frame
    }

    func captureInputFrame(_ budget: NativeCaptureBudget) throws -> CapturedObservation {
        try inputFrames.capture(budget: budget) { try backend.capture(budget: budget) }
    }

    func keyboardFocusFrame(_ budget: NativeCaptureBudget, hit point: CGPoint? = nil) throws -> CapturedObservation {
        if target.context["captureSource"] as? String == "preview_decoded_frame" {
            guard let cli = backend.cli else { throw NativeInputFrames.stale }
            return try inputFrames.keyboardFocus(budget: budget, identity: (cli.device, backend.generation),
                read: { frame in
                    guard let reader = self.backend.axpReader else { throw NativeInputFrames.stale }
                    return try reader.readFocus(device: cli.device, point: point, frame: frame) {
                        self.backend.cancellation.isCancelled || ProcessInfo.processInfo.systemUptime >= budget.deadline
                    }
                }, checkCancellation: { try self.backend.cancellation.check() })
        }
        let image = try captureInputFrame(budget)
        return try backend.keyboardFocusFrame(image: image, budget: budget, hit: point)
    }

    private func focusFailure(_ message: String, _ frame: CapturedObservation? = nil) -> ActionFailure {
        ActionFailure(code: "native_keyboard_focus_unverified", description: message, possiblyExecuted: false,
                      requiresObservation: true, rejectedCapture: frame)
    }
}

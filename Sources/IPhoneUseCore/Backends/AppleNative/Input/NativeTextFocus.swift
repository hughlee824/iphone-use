import Foundation
import IPhoneUseRunnerSupport

extension AppleInputAttempt {
    private static let focusTapStage = "before_focus_tap"

    func run(onInputStarted: @escaping () -> Void) throws -> [String: Any] {
        do { return try perform(onInputStarted: onInputStarted) } catch {
            let failure = (error as? ActionFailure).map(inputFrames.checkedRejection)
            let checkedFocusTap = preInputChecks.first?["stage"] as? String == Self.focusTapStage
            guard focusTapQueued
                || (failure != nil && (inputFrames.reads.attempts > 0 || checkedFocusTap))
            else {
                throw failure ?? error
            }
            var facts = failure?.result ?? [:]
            inputFrames.reads.record(in: &facts)
            if checkedFocusTap { facts["preInputChecks"] = preInputChecks }
            if focusTapQueued { facts["focusTapQueued"] = true }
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
        let use: NativeTextResponder.Use = action.insertsAtFocus ? .focusedEditor : .target
        if target.focusedTextContext != nil || editor.sameEditor(as: NativeTextResponder(source, use: use)) { return }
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
        try prepareTouchSurface()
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
                switchingFrom: editorContext,
                allowLocalSearch: backend.adaptiveExecution && !action.explicitGlobalGuard
                    && !action.explicitRegionGuard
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
        try budget.beginValidation(source: NativeCaptureBudget.focusSource)
        let plan = editorCheck
        // This is the final live focus read, including the expected search
        // value, after registration. No intermediate action needs a second read.
        let joinSearch = stage == "before_clipboard" || stage == "before_input"
        let joined = registeredKeyboardDuringInput
            && ((joinSearch && focusedTaskSearch) || plan?.joinsRegistration(stage: stage, input: textInput) == true)
        return try Self.checkEditorStages(stage, registered: registeredKeyboardDuringInput && !joined) {
            try self.checkEditorFocus(stage: $0, budget: budget, plan: plan, joined: joined)
        }
    }

    static func checkEditorStages<T>(_ stage: String, registered: Bool, check: (String) throws -> T) rethrows -> T {
        if registered && stage != "after_clipboard" { _ = try check("after_keyboard_registration") }
        return try check(stage)
    }

    private func checkEditorFocus(stage: String, budget: NativeCaptureBudget,
                                  plan: NativeEditorCheck?, joined: Bool) throws -> [String: Any] {
        guard let editor = target.textEditor, let cli = backend.cli, let reader = backend.axpReader else {
            throw NativeInputFrames.stale
        }
        let started = ProcessInfo.processInfo.systemUptime
        // A delegated Return uses one live read of the focused editor on
        // its own lease, just like a direct keyboard composition.
        let submission = action.searchSubmission && backend.adaptiveExecution && target.focusedTextContext != nil
        let search = searchValueOnEditor
        // HID registration may hide the software keyboard and move the field.
        // The live AX read already supplies its empty value and active responder.
        // A second element snapshot would also require identical layout.
        let insert = plan?.empty == true && stage == "before_input" && textInput?.usesPasteboard == false
        let confirmEditor = action.expectedText != nil && !(submission && action.taskSearchReturn) && !insert
        let lease = submission || search ? editor.lease : plan?.lease
        var checkedAt: Double?
        let payload = try NativeInputFrames.focusPayload({
            try reader.readFocus(device: cli.device, point: nil, confirmEditor: confirmEditor,
                                 editorLease: lease, frame: {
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
        let confirmed = matchFocus(editor, in: snapshot, stage: stage)
            && (!confirmEditor || payload["editorConfirmed"] as? Bool == true)
            && action.matchesEditorValue(snapshot.nodes, editor: editor, empty: plan?.empty == true)
        let comparison = editorContext?.compare(snapshot.nodes, collection: snapshot.collection)
        var facts: [String: Any] = ["stage": stage, "sameTextResponderConfirmed": confirmed,
                                    "validation": "foreground_text_responder", "joinedRegistration": joined,
                                    "selectiveEditorRead": lease != nil]
        facts["editorContext"] = comparison?.result
        let now = ProcessInfo.processInfo.systemUptime
        facts["focusValidationMs"] = (now - started) * 1000
        let lastRead = responderTime(payload, stage: stage, range: cutoff...now)
        facts["focusReadAgeMs"] = (now - lastRead) * 1000
        facts["liveEditorConfirmed"] = confirmEditor ? payload["editorConfirmed"] : nil
        facts["emptyInsertion"] = plan?.empty
        facts["deferredVisibilityCount"] = snapshot.collection["deferredVisibilityCount"]
        preInputChecks.append(facts)
        guard confirmed else { throw focusFailure("The original editor no longer has confirmed keyboard focus") }
        guard comparison?.accepted != false else {
            throw focusFailure("The observed editor context changed before text input")
        }
        if stage != "after_keyboard_registration" { budget.focusCheckUptime = lastRead }
        return facts
    }

    private func responderTime(_ payload: [String: Any], stage: String, range: ClosedRange<Double>) -> Double {
        guard stage == "before_input", textInput?.usesPasteboard == false,
              payload["editorConfirmed"] as? Bool == true, let recheck = payload["responderRecheckUptime"] as? Double,
              range.contains(recheck) else { return range.lowerBound }
        return recheck
    }

    // An AX round trip may itself take longer than the refresh interval. Renew
    // evidence once, on the original lease, without re-entering focus or dispatch.
    func finalInputCheck(_ check: [String: Any]) throws -> [String: Any] {
        let direct = validatesTextResponder && textInput?.usesPasteboard == false
        var now = ProcessInfo.processInfo.systemUptime
        var result = check
        if direct, let budget = inputBudget, timing.needsFreshFocus(budget, now: now, direct: true) {
            result = try checkEditorFocus(stage: "before_input", budget: budget, plan: editorCheck, joined: false)
            try checkInputControl()
            now = ProcessInfo.processInfo.systemUptime
        }
        try timing.checkBeforeDispatch(now: now, direct: direct)
        return result
    }

    func focusedNode(_ editor: NativeTextResponder, in snapshot: AXPSnapshot) -> AXNode? {
        editor.focusedNode(snapshot, source: target.context, screen: screenContext.screen.cgRect,
                           inserting: action.insertsAtFocus)
    }

    private func matchFocus(_ editor: NativeTextResponder, in snapshot: AXPSnapshot, stage: String) -> Bool {
        guard let focused = focusedNode(editor, in: snapshot) else { return false }
        // Keep the baseline within this edit. Do not add editor contents to the receipt.
        if stage == "before_input", case .composition = textInput {
            valueBeforeComposition = focused.attributes["textState"] as? String == "empty"
                ? "" : focused.value as? String
            selectionBeforeComposition = snapshot.editorSelection
        }
        return true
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

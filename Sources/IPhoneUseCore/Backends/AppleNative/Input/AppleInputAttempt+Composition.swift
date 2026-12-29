import Foundation
import IPhoneUseRunnerSupport

extension AppleInputAttempt {
    /// Prefer the attached keyboard on auto. Explicit keys, paste, touch-paste
    /// and clear keep their existing meanings. Do not touch the clipboard to
    /// find out whether the keyboard can enter the requested text.
    func keyboardTextPlan() -> KeyboardTextPlan? {
        guard let textInput, let text = action.fields["text"] as? String,
              let editor = target.textEditor, let source = target.textSource else { return nil }
        return textInput.keyboardPlan(for: text, method: action.fields["textMethod"] as? String) {
            // A keyboard belongs to the focused editor, not to every field in its process.
            // The destination may already have gained focus by the time we would tap it.
            let focusedAtCapture = target.focusedTextContext != nil && !focusTapQueued
            var keys = focusedAtCapture ? SystemKeyboard.keyLabels(source.nodes, owner: editor.pid) : []
            if !focusedAtCapture || (keys.isEmpty && textInput.usesPasteboard),
               let current = try? keyboardSnapshot(editor, until: timing.dispatchDeadline) {
                keys = SystemKeyboard.keyLabels(current.snapshot.nodes, owner: editor.pid)
            }
            return SystemKeyboard.Layout(keys: keys, role: editor.role)
        }
    }

    func compose(_ plan: KeyboardTextPlan) throws -> [String: Any] {
        guard let editor = target.textEditor, let mode = action.fields["mode"] as? String else {
            throw NativeInputFrames.stale
        }
        // Leave time for the command's final observation on the session socket.
        let deadline = timing.dispatchDeadline + 25
        let edit = selectionEdit(plan, mode: mode)
        var sampling = KeyboardSampling()
        let driver = KeyboardComposition(mode: mode, originalValue: valueBeforeComposition,
                                         reusingSelection: edit != nil, read: { remaining in
            try self.candidateView(remaining, editor: editor, until: deadline, sampling: &sampling)
        }, send: { operation in
            let start = ProcessInfo.processInfo.systemUptime
            defer { sampling.dispatch += ProcessInfo.processInfo.systemUptime - start }
            return try self.emit(operation, until: deadline)
        })
        var result = try driver.run(edit ?? plan)
        result["keyboardTiming"] = sampling.result
        return result
    }

    private func selectionEdit(_ plan: KeyboardTextPlan, mode: String) -> KeyboardTextPlan? {
        guard mode == "replace", target.focusedTextContext != nil, !focusTapQueued,
              action.expectedText == nil, action.toolbarSearchText == nil,
              let before = valueBeforeComposition, let selection = selectionBeforeComposition,
              let source = target.textSource, BatchFrame.matchesExpectedText(before, in: source.nodes),
              let requested = action.fields["text"] as? String else { return nil }
        return plan.edit(in: before, selection: selection, requested: requested)
    }

    private struct KeyboardSampling {
        var scoped = 0, full = 0
        var dispatch = 0.0, accessibility = 0.0, display = 0.0
        var result: [String: Any] {
            ["scopedReads": scoped, "fullReads": full, "dispatchMs": dispatch * 1000,
             "axMs": accessibility * 1000, "displayMs": display * 1000]
        }
    }

    // A private keyboard window supplies only exact numbered choices. For
    // touch, prefix, echo or expansion decisions use the ordinary live tree.
    private func candidateView(_ remaining: Substring, editor: NativeTextResponder, until deadline: TimeInterval,
                               sampling: inout KeyboardSampling) throws -> KeyboardComposition.View {
        guard let device = backend.cli?.device else { throw NativeInputFrames.stale }
        for scoped in editor.insertAlias == nil ? [true, false] : [false] {
            let start = ProcessInfo.processInfo.systemUptime
            let payload = try readKeyboard(editor, scoped: scoped, until: deadline)
            let projected = payload["keyboardProjection"] as? Bool == true
            let snapshot = try AXPSnapshot.decode(payload, device: device, keyboard: scoped)
            sampling.accessibility += ProcessInfo.processInfo.systemUptime - start
            if projected { sampling.scoped += 1 } else { sampling.full += 1 }
            let input = focusedNode(editor, in: snapshot)
            let keyboard = input.flatMap { SystemKeyboard.project(snapshot.nodes, input: $0, screen: snapshot.screen) }
            if projected && keyboard?.prefix(of: remaining)?.word != String(remaining) { continue }
            guard let input else { throw NativeInputFrames.stale }
            let check = ProcessInfo.processInfo.systemUptime
            try checkEditorDisplay(NativeCaptureBudget(requestDeadline: deadline))
            sampling.display += ProcessInfo.processInfo.systemUptime - check
            return KeyboardComposition.View(keyboard: keyboard, value: input.value as? String)
        }
        throw NativeInputFrames.stale
    }

    private func readKeyboard(_ editor: NativeTextResponder, scoped: Bool, until deadline: TimeInterval) throws
        -> [String: Any] {
        guard let reader = backend.axpReader, let device = backend.cli?.device else { throw NativeInputFrames.stale }
        let budget = NativeCaptureBudget(requestDeadline: deadline)
        try backend.checkInputAvailability(budget: budget)
        return try reader.readKeyboard(device: device, lease: editor.lease, scoped: scoped) {
            self.backend.cancellation.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline
        }
    }

    private func keyboardSnapshot(_ editor: NativeTextResponder, until deadline: TimeInterval) throws
        -> (snapshot: AXPSnapshot, input: AXNode) {
        guard let device = backend.cli?.device else { throw NativeInputFrames.stale }
        let payload = try readKeyboard(editor, scoped: false, until: deadline)
        let snapshot = try AXPSnapshot.decode(payload, device: device)
        try checkEditorDisplay(NativeCaptureBudget(requestDeadline: deadline))
        guard let input = focusedNode(editor, in: snapshot) else { throw NativeInputFrames.stale }
        return (snapshot, input)
    }

    private func emit(_ operation: KeyboardComposition.Operation, until deadline: TimeInterval)
        throws -> [String: Any] {
        func health() throws {
            try backend.checkInputCanContinue()
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw IPhoneUseError("native_input_deadline", "Keyboard input exceeded the session budget")
            }
        }
        try health()
        switch operation {
        case .keys(let keys, let mode, let spelling):
            return try hid.type(keys, mode: mode, composing: spelling, checkHealth: health)
        case .scroll(let grid):
            try prepareTouchSurface()
            let plan = try NativeSwipePlan(candidateGrid: grid, screen: screenContext.screen, rotation: rotation)
            return try hid.swipe(plan, checkHealth: health)
        case .touch(let rect):
            try prepareTouchSurface()
            let point = CGPoint(x: rect.cgRect.midX, y: rect.cgRect.midY)
            let mapped = try NativeCoordinateMapper.map(point, screen: screenContext.screen, rotation: rotation)
            return try hid.tap(mapped, checkHealth: health)
        }
    }
}

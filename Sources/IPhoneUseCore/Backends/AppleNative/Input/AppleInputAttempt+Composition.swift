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
        let driver = KeyboardComposition(mode: mode, originalValue: valueBeforeComposition, read: {
            let (snapshot, input) = try self.keyboardSnapshot(editor, until: deadline)
            let keyboard = SystemKeyboard.project(snapshot.nodes, input: input, screen: snapshot.screen)
            return KeyboardComposition.View(keyboard: keyboard, value: input.value as? String)
        }, send: { operation in
            try self.emit(operation, until: deadline)
        })
        return try driver.run(plan)
    }

    private func keyboardSnapshot(_ editor: NativeTextResponder, until deadline: TimeInterval) throws
        -> (snapshot: AXPSnapshot, input: AXNode) {
        guard let reader = backend.axpReader, let device = backend.cli?.device else { throw NativeInputFrames.stale }
        let budget = NativeCaptureBudget(requestDeadline: deadline)
        try backend.checkInputAvailability(budget: budget)
        let payload = try reader.read(device: device) {
            self.backend.cancellation.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline
        }
        let snapshot = try AXPSnapshot.decode(payload, device: device)
        try checkEditorDisplay(budget)
        let screen = screenContext.screen.cgRect
        guard let input = editor.focusedNode(snapshot, source: target.context, screen: screen) else {
            throw NativeInputFrames.stale
        }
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

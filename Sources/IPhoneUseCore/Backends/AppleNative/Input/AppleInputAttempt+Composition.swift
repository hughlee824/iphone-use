import Foundation
import IPhoneUseRunnerSupport

extension AppleInputAttempt {
    func compose(_ plan: KeyboardTextPlan) throws -> [String: Any] {
        guard let mode = action.fields["mode"] as? String else {
            throw NativeInputFrames.stale
        }
        // Leave time for the command's final observation on the session socket.
        let deadline = textDeadline
        let editor = keyboardEditor ?? target.textEditor
        let node = target.textSource.flatMap { source in
            if let alias = target.textEditor?.insertAlias { return source.nodes[alias.index] }
            return AXNode.keyboardFocus(in: source.nodes)
        }
        let value = node?.attributes["textState"] as? String == "empty" ? "" : node?.value as? String
        let initial = focusTapQueued ? nil : value
        var sampling = KeyboardSampling(lease: editor?.lease ?? "")
        let driver = KeyboardComposition(mode: mode, originalValue: initial,
                                         requested: action.fields["text"] as? String, change: { source in
            try self.keyboardSession?.change(to: source)
            sampling.lease = self.keyboardEditor?.lease ?? sampling.lease
        }, read: { remaining in
            try self.candidateView(remaining, editor: self.keyboardEditor ?? editor,
                                   until: deadline, sampling: &sampling)
        }, send: { operation in
            let start = ProcessInfo.processInfo.systemUptime
            defer { sampling.dispatch += ProcessInfo.processInfo.systemUptime - start }
            return try self.emit(operation, until: deadline)
        })
        do {
            var result = try driver.run(plan)
            result["keyboardTiming"] = sampling.result
            return result
        } catch let failure as ActionFailure {
            var result = failure.result ?? [:]
            if result["possibleClipping"] != nil, let editor = keyboardEditor ?? editor {
                hid.clippedEdit = NativeClippedEdit(editor: editor, context: target.context)
            }
            result["keyboardTiming"] = sampling.result
            throw ActionFailure(code: failure.code, description: failure.description,
                                possiblyExecuted: failure.possiblyExecuted,
                                requiresObservation: failure.requiresObservation,
                                result: result, rejectedCapture: failure.rejectedCapture)
        }
    }

    private struct KeyboardSampling {
        var lease: String
        var recovery: [String: Any]?
        var scoped = 0, full = 0
        var dispatch = 0.0, accessibility = 0.0, display = 0.0
        var result: [String: Any] {
            var facts: [String: Any] = [
                "scopedReads": scoped, "fullReads": full, "dispatchMs": dispatch * 1000,
                "axMs": accessibility * 1000, "displayMs": display * 1000
            ]
            facts["candidateRecovery"] = recovery
            return facts
        }

        mutating func sample(_ read: (String) throws -> AXCandidateRead) throws -> AXCandidateRead {
            let start = ProcessInfo.processInfo.systemUptime
            defer { accessibility += ProcessInfo.processInfo.systemUptime - start }
            do {
                let view = try read(lease)
                lease = view.lease
                if let diagnostics = view.recovery { recovery = diagnostics }
                if view.projected { scoped += 1 } else { full += 1 }
                return view
            } catch let failure as IPhoneUseError {
                if let diagnostics = failure.diagnostics["axReadDiagnostics"] as? [String: Any] {
                    recovery = diagnostics
                }
                throw failure
            }
        }
    }

    // A private keyboard window supplies only exact numbered choices. For
    // touch, prefix, echo or expansion decisions use the ordinary live tree.
    private func candidateView(_ remaining: Substring, editor: NativeTextResponder?, until deadline: TimeInterval,
                               sampling: inout KeyboardSampling) throws -> KeyboardComposition.View {
        guard let reader = backend.axpReader, let device = backend.cli?.device else { throw NativeInputFrames.stale }
        guard let editor else { return try systemCandidates() }
        for scoped in editor.insertAlias == nil ? [true, false] : [false] {
            try backend.checkInputAvailability(budget: NativeCaptureBudget(requestDeadline: deadline))
            let read = try sampling.sample { lease in
                try reader.readCandidates(device: device, lease: lease, scoped: scoped) {
                    self.backend.cancellation.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline
                }
            }
            let snapshot = read.snapshot
            let input = editor.candidateNode(read, source: target.context, screen: screenContext.screen.cgRect)
            let keyboard = input.flatMap { SystemKeyboard.project(snapshot.nodes, input: $0, screen: snapshot.screen) }
            if read.projected && keyboard?.prefix(of: remaining)?.word != String(remaining) { continue }
            guard let input else { throw NativeInputFrames.stale }
            let check = ProcessInfo.processInfo.systemUptime
            try checkEditorDisplay(NativeCaptureBudget(requestDeadline: deadline))
            sampling.display += ProcessInfo.processInfo.systemUptime - check
            return KeyboardComposition.View(keyboard: keyboard, value: input.value as? String)
        }
        throw NativeInputFrames.stale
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
            return try hid.type(keys, mode: mode, composing: spelling,
                                separatorAfter: keyboardSession?.separatorAfter ?? 0, checkHealth: health)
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

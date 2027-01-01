import Foundation

extension AppleInputAttempt {
    func planInput(fallback: NativeTextInput, attached: Bool) throws -> NativeTextInput {
        let text = validatedValue(action.fields["text"], as: String.self)
        let mode = validatedValue(action.fields["mode"], as: String.self)
        keyboardEditor = target.textEditor
        let start = initialKeyboard(attached: attached)
        let clipped = hid.clippedEdit?.matches(keyboardEditor, context: target.context) == true
        hid.clippedEdit = nil
        let provider = backend.textInsertion
        let request = TextInputPlanner(text: text, mode: mode, canInsert: provider?.supports(mode: mode) == true,
                                       canSetValue: keyboardEditor != nil && backend.deviceLock != nil,
                                       space: start.space, priorClipping: clipped)
        if start.source == .unknown {
            // A partial keyboard can expose Return without its alphabet.
            // Preserve plain HID plus LF when the editor supports it.
            if start.multiline, text.contains("\n"),
               let plan = KeyboardTextPlan(text, layout: .init(pinyin: false, lineBreak: true)) {
                return .composition(plan)
            }
            if request.canInsert, let provider, fallback.usesPasteboard { return .extensionInsert(provider, text) }
            return fallback
        }
        let session = makeSession(initial: start)
        keyboardSession = session
        let unused = hid.registeredKeyboard != nil && !hid.keyboardUsed
        switch try session.resolve(request, unusedRegistration: unused) {
        case .keyboard(let plan):
            // Preserve raw ASCII receipts when no composition, switch or
            // special spacing is needed. Explicit key requests never enter here.
            if case .keyboard = fallback, !text.contains("  "), plan.pieces.count == 2,
               plan.pieces.first == .source(start.source), plan.pieces.last == .keys(text) { return fallback }
            return .composition(plan)
        case .extensionInsert:
            if let provider { return .extensionInsert(provider, text) }
            return fallback
        case .retype(let match): return .retype(match)
        case .paste: return .pasteboard(text)
        }
    }

    private func initialKeyboard(attached: Bool) -> NativeKeyboardSession.State {
        // Registration changes iOS's keyboard window. The first modifier
        // report can otherwise arrive before the new device is bound. Use
        // the new layout when available without requiring a focus echo.
        if !focusTapQueued, let capture = target.textSource {
            if let editor = keyboardEditor {
                let start = state(capture.nodes, editor: editor)
                if start.source != .unknown || start.multiline {
                    if attached, let live = currentKeyboard(), live.source != .unknown || live.multiline { return live }
                    return start
                }
            }
            if let emoji = EmojiKeyboard.detect(capture.screenshot) { return emoji }
        }
        return currentKeyboard() ?? .init(source: .unknown, multiline: false)
    }

    private func state(_ nodes: [AXNode], editor: NativeTextResponder,
                       selection: Range<Int>? = nil) -> NativeKeyboardSession.State {
        let keys = SystemKeyboard.keyLabels(nodes, owner: editor.pid)
        let layout = SystemKeyboard.Layout(keys: keys, role: editor.role)
        return .init(source: .visible(keys: keys), multiline: layout.lineBreak,
                     space: editor.space(in: nodes, selection: selection))
    }

    private func makeSession(initial: NativeKeyboardSession.State) -> NativeKeyboardSession {
        NativeKeyboardSession(initial: initial, menu: { [unowned self] in
            // Row order and the highlighted trait live in the structure.
            // Resolving unrelated app controls can outlast the open picker.
            (try? liveKeyboard(demand: .visualPoint)).flatMap { KeyboardMenu(nodes: $0.nodes) }
        }, observe: { [unowned self] in
            currentKeyboard()
        }, select: { [unowned self] read, choose in
            try hid.selectKeyboard(read: read, choose: choose, selectorAfter: keyboardSession?.selectorAfter ?? 0,
                                   checkHealth: backend.checkInputCanContinue)
        }, exitEmoji: { [unowned self] in
            _ = try hid.type([[0xe0, 0x2c]], checkHealth: backend.checkInputCanContinue)
        }, recover: { [unowned self] in
            liveSourceAfterSwitch()
        })
    }

    private func liveKeyboard(demand: AXDemand = .full) throws -> AXPSnapshot {
        guard let reader = backend.axpReader, let device = backend.cli?.device else { throw NativeInputFrames.stale }
        let end = textDeadline
        let payload = try reader.read(device: device, demand: demand) {
            self.backend.cancellation.isCancelled || ProcessInfo.processInfo.systemUptime >= end
        }
        return try AXPSnapshot.decode(payload, device: device)
    }

    // The system Emoji panel can make the entire application tree unreadable.
    // Inspect it only for an unresolved source switch. Missing evidence changes
    // neither the receipt for the text nor the requested editing method.
    private func liveSourceAfterSwitch() -> NativeKeyboardSession.State? {
        guard hid.isAvailable else { return nil }
        let budget = NativeCaptureBudget(requestDeadline: textDeadline, purpose: .observation)
        guard let image = try? backend.capture(budget: budget),
              image.metadata["displayID"] as? UInt64 == target.context["displayID"] as? UInt64,
              image.metadata["displayUniqueID"] as? String == target.context["displayUniqueID"] as? String
        else { return nil }
        return EmojiKeyboard.detect(image.screenshot) ?? currentKeyboard()
    }

    private func currentKeyboard() -> NativeKeyboardSession.State? {
        guard let snapshot = try? liveKeyboard() else { return nil }
        if let node = AXNode.keyboardFocus(in: snapshot.nodes),
           let live = NativeTextResponder(node: node, cleanup: snapshot.cleanup, bundle: snapshot.bundle,
                                          insertAlias: nil, allowCoveredFocus: true) {
            // A layout refresh can reveal a different focused control.
            // Its keys describe the keyboard, but its AX identity must
            // never replace an explicitly addressed write destination.
            if action.reference.node == nil || live.sameEditor(as: target.textEditor) {
                keyboardEditor = live
            } else {
                keyboardEditor = nil
            }
            return state(snapshot.nodes, editor: live, selection: snapshot.editorSelection)
        }
        guard let editor = keyboardEditor else { return nil }
        return state(snapshot.nodes, editor: editor)
    }

    func systemCandidates() throws -> KeyboardComposition.View {
        let snapshot = try liveKeyboard()
        let keyboard = SystemKeyboard.project(snapshot.nodes, screen: snapshot.screen)
        return .init(keyboard: keyboard, value: AXNode.keyboardFocus(in: snapshot.nodes)?.value as? String)
    }
}

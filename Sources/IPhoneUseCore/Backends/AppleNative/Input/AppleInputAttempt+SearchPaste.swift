import Foundation

extension AppleInputAttempt {
    // Only the original, already focused search editor is eligible. Never recover
    // across a focus tap, a changed value, a reader replacement or another paste.
    var focusedTaskSearch: Bool {
        guard action.taskSearchEdit, backend.adaptiveExecution, validatesTextResponder,
              !focusTapQueued, editorContext == nil, target.focusedTextContext != nil,
              !action.explicitGlobalGuard, !action.explicitRegionGuard,
              let editor = target.textEditor, editor.insertAlias == nil, let source = target.textSource,
              editor == NativeTextResponder(source),
              let before = action.expectedText ?? action.toolbarSearchText,
              action.fields["mode"] as? String == (before.isEmpty || action.taskSearchCandidate != nil
                                                     ? "insert" : "replace") else { return false }
        if action.toolbarSearchText != nil {
            return TaskSearchValue.matches(before, in: source.nodes, editor: editor)
        }
        return editor.role == "search_field" && BatchFrame.matchesExpectedText(before, in: source.nodes)
    }

    // An empty custom editor may need a visible sibling placeholder.
    // For a replacement the exact prior value comes from the editor itself.
    var searchValueOnEditor: Bool {
        (action.expectedText != nil || action.toolbarSearchText?.isEmpty == false) && focusedTaskSearch
    }

    var canStartSearchPaste: Bool {
        guard let previous = backend.pasteboard else { return true }
        return previous.finished || (!previous.hasAttemptedWrite && previous.available)
    }

    func checkInputControl() throws {
        try backend.cancellation.check()
        try backend.checkInputAvailability(budget: inputBudget)
        if !validatesTextResponder, !usesGestureDisplay, let inputBudget { try inputFrames.verify(budget: inputBudget) }
    }

    func checkStagedPaste(renew: Bool) throws -> [String: Any] {
        guard let clipboard = backend.pasteboard else { throw NativeInputFrames.stale }
        let source = action.reference.observation
        let token = renew ? clipboard.stagedTransaction(for: source) : nil
        // A clipboard operation can trigger UI. Always recheck against the original observation.
        let check = try validatePaste(clipboard) { try preflight(stage: "after_clipboard") }
        guard let token, let budget = inputBudget,
              timing.needsFreshFocus(budget, now: ProcessInfo.processInfo.systemUptime) else { return check }

        // The first read succeeded, but its evidence aged out before any shortcut.
        // Renew only the evidence, once, inside the same validation and request deadlines.
        try requireStage(clipboard, token: token)
        budget.focusCheckUptime = nil
        let fresh = try validatePaste(clipboard) {
            try confirmTextFocus(stage: "after_clipboard", budget: budget)
        }
        try requireStage(clipboard, token: token)
        return fresh
    }

    private func requireStage(_ clipboard: NativeTextPasteboard, token: String) throws {
        guard try backend.requireHID() === hid, backend.pasteboard === clipboard, !focusTapQueued, editorContext == nil,
              clipboard.stagedTransaction(for: action.reference.observation) == token else {
            throw NativeInputFrames.stale
        }
    }

    private func validatePaste(_ clipboard: NativeTextPasteboard,
                               focus: () throws -> [String: Any]) throws -> [String: Any] {
        var checkedAt: TimeInterval?
        let check = try clipboard.validateForPaste {
            let facts = try focus()
            checkedAt = ProcessInfo.processInfo.systemUptime
            return facts
        }
        let ownedAt = ProcessInfo.processInfo.systemUptime
        try checkInputControl()
        if let checkedAt, let cutoff = inputBudget?.focusCheckUptime, let index = preInputChecks.indices.last {
            let now = ProcessInfo.processInfo.systemUptime
            preInputChecks[index]["clipboardOwnershipMs"] = (ownedAt - checkedAt) * 1000
            preInputChecks[index]["controlCheckMs"] = (now - ownedAt) * 1000
            preInputChecks[index]["focusAgeBeforeDispatchMs"] = (now - cutoff) * 1000
        }
        return check
    }
}

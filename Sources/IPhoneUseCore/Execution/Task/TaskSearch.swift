import Foundation

extension TaskLine {
    func searchPrompt(in bounds: CGRect, includeHint: Bool) -> Bool {
        guard box.midY < bounds.height * 0.20 || box.midY > bounds.height * 0.78 else {
            return false
        }
        if confidence >= 0.77, TaskTarget.isSearch(text) { return true }
        guard includeHint, confidence >= 0.5, box.midX < bounds.width * 0.7 else { return false }
        let title = key.trimmingCharacters(in: .symbols.union(.punctuationCharacters).union(.whitespaces))
        if TaskTarget.namesSearch(title) { return true }
        // OCR can join a leading icon to a placeholder as one extra glyph.
        let parts = title.split(separator: " ", maxSplits: 1)
        return parts.count == 2 && parts[0].count == 1 && TaskTarget.namesSearch(String(parts[1]))
    }
}

extension TaskPage {
    static let noSearch = IPhoneUseError(
        "task_search_unavailable", "No automatic search entry. Use point to focus or type directly in an open editor."
    )

    var searchKey: Bool {
        frame.inputKeyboard?.searchAction == true ||
            frame.elements.contains { $0.role == "key" && TaskTarget.isSearch($0.label) }
    }

    func searchField() throws -> TaskElement? {
        if let editor = (editingHint ?? confirmedEcho)?.responder { return editor }
        return try nativeSearch.get()
    }

    func reboundSearchField(_ field: TaskElement, from source: TaskPage) throws -> TaskElement? {
        // After a known non-dispatch, a new AX connection can describe the
        // focused search independently. Never compare object IDs across leases.
        if let prior = source.frame.axLease, let current = frame.axLease, prior != current,
           field.role == "search_field", field.focused, field.state == "empty" {
            guard let live = try nativeSearch.get(), live.role == field.role, live.focused,
                  live.state == "empty", live.identifier == field.identifier, live.label == field.label,
                  live.identity != nil else { return nil }
            return live
        }
        guard let candidate = try searchField(), candidate.role == field.role else { return nil }
        if let identity = field.identity {
            guard candidate.identity == identity else { return nil }
            if source.continuous || (field.focused && candidate.focused &&
                frame.axLease != nil && frame.axLease == source.frame.axLease) { return candidate }
        }
        guard candidate.identifier == field.identifier, candidate.label == field.label,
              candidate.rect.matches(field.rect) else { return nil }
        return candidate
    }

    func resolveSearchField() throws -> TaskElement? {
        let fields = frame.elements.filter { item in
            guard item.isEditor, frame.bounds.contains(item.center) else { return false }
            if item.representsSearch(in: frame.bounds) { return true }
            return item.box.midY < frame.bounds.height * 0.24 && frame.elements.contains {
                $0.role == "button" && TaskTarget.isSearch($0.label) && abs($0.box.midY - item.box.midY) < 12
                    && $0.box.minX >= item.box.maxX
            }
        }
        let active = fields.filter(\.focused)
        let candidates = active.isEmpty ? fields : active
        guard let first = candidates.first else { return frame.searchReturnEditor }
        // Multiple paths to the same bar describe one focus action.
        guard candidates.dropFirst().allSatisfy({ $0.rect.matches(first.rect) }) else { throw TaskTarget.ambiguous }
        return first
    }

    func searchEntry(history: SearchEntryHistory = SearchEntryHistory()) throws -> TaskTarget? {
        if let field = try searchField() { return focusTarget(field) }
        let entries = frame.elements.filter {
            !$0.isEditor && ["button", "unknown", "tab", "link"].contains($0.role)
                && TaskTarget.isSearch($0.label) && frame.bounds.contains($0.center)
        }
        let targets = entries.map { TaskTarget(point: $0.center, source: "ax", label: $0.label) }
        if let surface = searchSurfaceTarget(alongside: entries) { return surface }
        if let hit = try TaskTarget.one(history.ranked(targets, on: frame)) { return hit }
        guard !frame.hasKeys else { return nil }
        if let hit = try iconEntry() { return hit }
        return try visualSearch(history: history)
    }

}

extension TaskExecution {
    private func searchSurface(_ initial: TaskPage, for step: TaskStep) throws -> TaskPage {
        var page = initial
        let scoped = controller?.criteria.scopeTitle != nil || controller?.criteria.searchScopes.isEmpty == false
        if !scoped, !page.enteredSearchBar, let entry = page.preferredEntry(for: step) {
            return try enterSearchBar(entry, on: page)
        }
        if page.enteredSearchBar || page.searchKey || (!scoped && page.frame.hasKeys) { return page }
        if scoped, let destination = try enterScope(page) { return destination }
        if controller != nil, page.frame.deferredSearchEditor, try page.searchField() == nil {
            page = try refresh(page)
            if !scoped, page.hasKeyboardEvidence { return page }
            if scoped, let destination = try enterScope(page) { return destination }
        }
        guard !page.searchKey, page.frame.searchHint == nil, try page.searchField() == nil,
              !page.frame.elements.contains(where: { $0.isEditor && $0.focused }) else { return page }
        page = try searchMenu(on: page)
        if let controller, let entry = try page.scopedEntry(controller.criteria) {
            try remember(page, controller: controller)
            return try openSearch(entry, on: page)
        }
        if scoped { throw TaskTarget.searchScope }
        guard let entry = try page.searchEntry(history: searchEntries) else { return page }
        return try enterSearchBar(entry, on: page)
    }

    private func enterSearchBar(_ entry: TaskTarget, on page: TaskPage) throws -> TaskPage {
        if !page.needsSearchFocus(at: entry.point) {
            page.enteredSearchBar = true
            return page
        }
        let next = try openSearch(entry, on: page)
        searchEntries.record(entry, from: page, to: next)
        return next
    }

    func query(_ step: TaskStep, on initial: TaskPage) throws -> TaskQueryResult {
        if let input = controller?.composition, input.continues(step) {
            let page = try finishComposition(input, on: initial)
            return try submitIfNeeded(step, on: page)
        }
        if let controller {
            // Issued and entered queries describe evidence for the planner.
            // Neither is a reason to drop a new command with the same text.
            controller.composition = nil
            controller.edits[step.text] = nil
        }
        let choice = controller?.lookupChoice(for: step, pending: pending)
        if let destination = initial.shortcut(to: choice) { return destination }
        let page = try searchSurface(initial, for: step)
        if page !== initial, let destination = page.shortcut(to: choice) { return destination }
        // A semantic lookup may have landed on a list instead of an input
        // surface. Give the planner the actual destination and issue no new
        // navigation there. Explicit commands do not enter this resolver.
        if !page.enteredSearchBar, !page.hasKeyboardEvidence, page.searchEditorHint == nil {
            throw TaskPage.noSearch
        }
        return try beginQuery(step, on: page, choice: choice)
    }

    private func beginQuery(_ step: TaskStep, on initial: TaskPage, choice: TaskStep?) throws -> TaskQueryResult {
        let item = initial.searchEditorHint
        // A semantic search can submit the exact current text. Explicit edits
        // (before, live or literal input) always write, including equal text.
        // Never substitute a history row or an app completion for a command.
        if step.submit, step.before == nil, controller?.criteria.literalInput != true,
           item?.focused == true, item?.hasExactValue(step.text) == true {
            return try submitIfNeeded(step, on: initial)
        }
        let (ready, editor) = try readyToEdit(item, on: initial)
        if ready !== initial, let destination = ready.shortcut(to: choice) { return destination }
        let page = try fill(step, field: editor, on: ready)
        return try submitIfNeeded(step, on: page)
    }

    private func submitIfNeeded(_ step: TaskStep, on page: TaskPage) throws -> TaskQueryResult {
        if !step.submit { return TaskQueryResult(page: page) }
        let result = try submit(step, on: page)
        return try TaskQueryResult(page: confirmSearch(step, from: page, on: result))
    }

    func confirmSearch(_ step: TaskStep, from source: TaskPage, on result: TaskPage) throws -> TaskPage {
        if let ready = try submittedResult(step, on: result) { return ready }
        var page = result
        for attempt in 0...1 {
            let confirmed: Bool
            if result.controlRestoredAfter == .released {
                confirmed = page.recoveredSubmission(step.text, from: source)
            } else {
                confirmed = try page.confirmsSearch(step.text)
            }
            if confirmed {
                lastInputUnresolved = false
                submitted = step.text
                controller?.issued.insert(step.text)
                return try firstResultIfNeeded(step, on: page)
            }
            if attempt == 0 { page = try refresh(page) }
        }
        throw IPhoneUseError("task_query_unconfirmed", "Inspect the current view and the intended destination.")
    }

    private func fill(_ step: TaskStep, field: TaskElement?, on page: TaskPage) throws -> TaskPage {
        var source = page
        var target = field
        var before = step.before ?? field?.completeValue
        var edited: TaskPage
        do {
            edited = try edit(step, before: before, in: field, page: page)
        } catch let failure as IPhoneUseError {
            guard canRecover(failure, from: page), let fresh = current else { throw failure }
            if let preferred = fresh.preferredEntry(for: step) {
                source = try enterSearchBar(preferred, on: fresh)
                target = source.searchEditorHint
            } else {
                let rebound = field.flatMap { try? fresh.reboundSearchField($0, from: page) }
                guard rebound != nil || fresh.hasKeyboardEvidence else { throw failure }
                (source, target) = try readyToEdit(rebound ?? fresh.searchEditorHint, on: fresh)
            }
            before = step.before ?? target?.completeValue
            edited = try edit(step, before: before, in: target, page: source)
        }
        rememberSearchOrigin(on: source, editor: target)
        var proof = TaskSearchEdit(source: source, field: target, before: before, text: step.text)
        // The device owns initial encoding. Only reconstruct a pending spelling
        // from an actual raw-key receipt, never from a completed composition.
        // The native planner may have changed input sources and restored
        // them. The pre-edit picture cannot describe a pending spelling then.
        let rawKeys = lastFacts["inputSource"] == nil && lastFacts["composition"] == nil
        // With no editor at either end there is no marked text to resume.
        // A pre-edit layout alone must not interrupt an otherwise released edit.
        let canResume = rawKeys && (target != nil || edited.searchEditorHint != nil)
        let keyboard = canResume ? pendingSpelling(step, on: source) : nil
        let transaction = try proof.transaction(lastFacts, keystrokes: keyboard?.keys)
        // Some layouts identify themselves only after the first keys.
        let inline = controller != nil && rawKeys && transaction == nil &&
            needsLiteralChoice(step.text, proof: proof, page: edited)
        if let spelling = keyboard?.keys ?? (inline ? step.text : nil) {
            let input = TaskPendingComposition(step: step, edit: proof, spelling: spelling)
            let finished = try finishComposition(input, on: edited)
            confirmLiveResult(step, original: source, finished: finished)
            return finished
        }
        controller?.edits[step.text] = proof
        let typed = try confirmEdit(proof, on: edited)
        var finished = typed
        if let token = transaction?.finishTransaction {
            finished = try send("text-finish", ["transaction": token], from: typed)
            lastInputUnresolved = false
        }
        confirmLiveResult(step, original: source, finished: finished)
        return finished
    }

    private func needsLiteralChoice(_ text: String, proof: TaskSearchEdit, page: TaskPage) -> Bool {
        page.frame.inputKeyboard?.numbered == true && TaskSearchKeys.singleWord(text)
            && proof.markedEditor(on: page) != nil
    }

    private func rememberSearchOrigin(on page: TaskPage, editor: TaskElement?) {
        guard controller != nil, editor?.value == "", !page.frame.visual, !page.frame.interrupted else { return }
        memory.emptySearch(on: page.frame.observation)
        controller?.preserveSearchOrigin(page)
    }

    private func edit(_ step: TaskStep, before: String?, in field: TaskElement?, page: TaskPage)
        throws -> TaskPage {
        // A query supplies the whole term. Unknown previous text is not an empty field.
        var fields: TaskReply = ["text": step.text, "mode": before == "" ? "insert" : "replace"]
        fields["expectedText"] = before
        if controller != nil || page.editingHint?.toolbar != nil { fields["taskSearchEdit"] = true }
        return try dispatchEdit(fields, step: step, field: field, before: before, from: page)
    }

    private func dispatchEdit(_ fields: TaskReply, step: TaskStep, field: TaskElement?,
                              before: String?, from page: TaskPage) throws -> TaskPage {
        do {
            return try send("type", fields, from: page)
        } catch let failure as IPhoneUseError {
            var proof = TaskSearchEdit(source: page, field: field, before: before, text: step.text)
            if failure.code == "native_ime_selection", let controller, controller.entry == .delegated,
               let live = current {
                let progress: String
                if proof.observedClipping(lastFacts, on: live) {
                    progress = "partial_spelling"
                } else if let interrupted = proof.interrupted(step, facts: lastFacts, on: live) {
                    controller.composition = interrupted
                    progress = "spelling_visible"
                } else {
                    throw failure
                }
                lastInputUnresolved = false
                if let index = trace.lastIndex(where: { $0["op"] as? String == "type" }) {
                    trace[index]["progress"] = progress
                }
            }
            throw failure
        }
    }

}

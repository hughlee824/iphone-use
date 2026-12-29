import Foundation

extension TaskPage {
    static let noSearch = IPhoneUseError("task_search_unavailable", "Identify the visible search field or search entry")

    var searchKey: Bool {
        frame.elements.contains { $0.role == "key" && TaskTarget.isSearch($0.label) }
    }

    func searchField() throws -> TaskElement? {
        if let editor = (editingHint ?? confirmedEcho)?.responder, delegated || !frame.partial,
           !frame.elements.contains(where: { $0.focused && $0.ref != editor.ref }) { return editor }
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
            if source.delegated || (field.focused && candidate.focused &&
                frame.axLease != nil && frame.axLease == source.frame.axLease) { return candidate }
        }
        guard candidate.identifier == field.identifier, candidate.label == field.label,
              candidate.rect.matches(field.rect) else { return nil }
        return candidate
    }

    func resolveSearchField() throws -> TaskElement? {
        let fields = frame.elements.filter { item in
            guard item.isEditor, !item.disabled, frame.bounds.contains(item.center) else { return false }
            if item.isSearch { return true }
            return item.box.midY < frame.bounds.height * 0.24 && frame.elements.contains {
                $0.role == "button" && TaskTarget.isSearch($0.label) && abs($0.box.midY - item.box.midY) < 12
                    && $0.box.minX >= item.box.maxX
            }
        }
        let active = fields.filter(\.focused)
        if active.count == 1 { return active.first }
        guard fields.count < 2 else { throw TaskTarget.ambiguous }
        return fields.first
    }

    func searchEntry() throws -> TaskTarget? {
        let entries = frame.elements.filter {
            !$0.isEditor && !$0.disabled && ["button", "unknown", "tab", "link"].contains($0.role)
                && TaskTarget.isSearch($0.label) && clear($0.center, except: $0.ref)
        }
        let targets = entries.map { TaskTarget(point: $0.center, source: "ax", label: $0.label) }
        if let hit = try TaskTarget.one(targets) { return hit }
        guard !frame.hasKeys else { return nil }
        if let hit = try iconEntry() { return hit }
        let visible = try vision().lines.filter { line in
            line.confidence >= 0.77 && TaskTarget.isSearch(line.text)
                && (line.box.midY < frame.bounds.height * 0.20 || line.box.midY > frame.bounds.height * 0.78)
        }
        return try TaskTarget.one(visible.compactMap {
            let point = CGPoint(x: $0.box.midX, y: $0.box.midY)
            return clear(point) ? TaskTarget(point: point, source: "ocr", label: $0.text) : nil
        })
    }

    /// Exact, already-visible suggestions only. A matching string in the search
    /// editor, keyboard, arbitrary result or message history is not a suggestion.
    func suggestion(_ step: TaskStep) throws -> TaskTarget? {
        if let hint = frame.searchHint, hint.suggestions != nil {
            return try visibleSuggestion(step, hint: hint)
        }
        guard step.submit, searchKey, !TaskTarget.sensitive(step.text),
              try searchField() != nil || frame.searchHint != nil,
              !frame.elements.contains(where: { $0.focused && !$0.isSearch && $0.box.midY > frame.bounds.height * 0.3 })
        else { return nil }
        let top = max(0.13 * frame.bounds.height, try searchField()?.box.maxY ?? 0)
        let bottom = frame.elements.filter { $0.role == "key" }.map(\.box.minY).min() ?? frame.bounds.midY
        func eligible(_ line: TaskLine) -> Bool {
            line.box.midY > top && line.box.maxY < bottom && line.confidence >= 0.7
                && TaskString.key(line.text) == TaskString.key(step.text)
        }
        let native = labels.filter(eligible)
        let matches = native.isEmpty ? try vision().lines.filter(eligible) : native
        return try TaskTarget.one(matches.compactMap { item in
            let center = CGPoint(x: item.box.midX, y: item.box.midY)
            return clear(center) ? TaskTarget(point: center, source: native.isEmpty ? "ocr" : "ax",
                                              label: item.text) : nil
        })
    }
}

extension TaskExecution {
    private func searchSurface(_ initial: TaskPage) throws -> TaskPage {
        var page = initial
        if controller != nil, !page.searchKey, page.frame.deferredSearchEditor, try page.searchField() == nil {
            page = try refresh(page)
        }
        guard !page.searchKey, page.frame.searchHint == nil, try page.searchField() == nil else { return page }
        page = try searchMenu(on: page)
        if let controller, let entry = try page.scopedEntry(controller.criteria) {
            try remember(page, controller: controller)
            return try openSearch(entry, on: page)
        }
        if let criteria = controller?.criteria, criteria.scopeTitle != nil || !criteria.searchScopes.isEmpty {
            throw TaskTarget.searchScope
        }
        guard let entry = try page.searchEntry() else { return page }
        return try openSearch(entry, on: page)
    }

    func query(_ step: TaskStep, on initial: TaskPage) throws -> TaskPage {
        if let input = controller?.composition {
            guard input.step.text == step.text else { throw TaskComposition.unconfirmed }
            let page = try finishComposition(input, on: initial, reviewed: true)
            if !input.step.submit || controller?.issued.contains(step.text) == true { return page }
            let result = try submit(input.step, on: page, edited: true)
            return try confirmSearch(input.step, from: page, on: result)
        }
        if let proof = controller?.edits[step.text] {
            if !step.submit {
                guard proof.echo(on: initial) != nil else { throw TaskPage.noSearch }
                return initial
            }
            let result = try submit(step, on: initial, edited: true)
            return try confirmSearch(step, from: initial, on: result)
        }
        return try beginQuery(step, on: initial)
    }

    private func beginQuery(_ step: TaskStep, on initial: TaskPage) throws -> TaskPage {
        var page = try searchSurface(initial)
        var field = try page.searchField()
        if let item = field, item.role != "search_field", !item.focused, item.value == step.before,
           step.before != nil, page.clear(item.center, except: item.ref) {
            page = try focusRefinement(item, on: page)
            field = try page.searchField()
        }
        if let field, let existing = field.value, !existing.isEmpty,
           field.state == "nonempty", existing != step.text, existing != step.before {
            throw IPhoneUseError("task_query_changed", "Preserve the existing search or identify its exact value")
        }
        let literal = controller?.criteria.literalInput == true
        if literal, step.before == nil, field?.state == "nonempty" {
            throw IPhoneUseError("task_query_changed", "An empty search editor is required for the first input")
        }
        // Suggestions are a shortcut on entry only. Once we have the text,
        // never chase an asynchronous completion or clear it to reveal history.
        let direct = page.delegated && (field?.value?.isEmpty == false || field?.role == "search_field" ||
            field.flatMap(page.searchButton) != nil)
        var suggestion = try literal || direct ? nil : page.suggestion(step)
        var prior = step.before
        if !direct, suggestion == nil, let cleared = try revealSuggestion(step, field: field, on: page) {
            page = cleared
            prior = nil
            field = try page.searchField()
            suggestion = try literal ? nil : page.suggestion(step)
        }
        if let hit = suggestion {
            controller?.rememberSuggestions(on: page, remaining: pending.dropFirst())
            let result = try chooseSuggestion(hit, for: step, on: page)
            return try confirmSearch(step, from: page, on: result)
        }
        guard let item = field, item.role == "search_field" || controller != nil,
              page.frame.searchHint?.toolbar != .visual || page.delegated
        else { throw TaskPage.noSearch }
        let editing = item.value != step.text || item.state == "empty"
        if editing {
            let (ready, editor) = try readyToEdit(item, on: page)
            page = try fill(step, field: editor, before: prior ?? "", on: ready)
            if controller?.issued.contains(step.text) == true { return page }
        }
        if !step.submit { return page }
        let result = try submit(step, on: page, edited: editing)
        return try confirmSearch(step, from: page, on: result)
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
                return try waitForResults(step, from: source, on: page)
            }
            if attempt == 0 { page = try refresh(page) }
        }
        throw IPhoneUseError("task_query_unconfirmed", "Inspect the search results. Do not repeat the query.")
    }

    private func fill(_ step: TaskStep, field: TaskElement, before: String, on page: TaskPage) throws -> TaskPage {
        var source = page
        var target = field
        var edited: TaskPage
        var keyboard: TaskSearchKeys?
        do {
            (edited, keyboard) = try edit(step, before: before, in: field, page: page)
        } catch let failure as IPhoneUseError {
            guard canRecover(failure, from: page), let fresh = current,
                  let rebound = try fresh.reboundSearchField(field, from: page) else { throw failure }
            source = fresh
            target = rebound
            (edited, keyboard) = try edit(step, before: before, in: rebound, page: fresh)
        }
        rememberSearchOrigin(on: source, editor: target)
        var proof = TaskSearchEdit(source: source, field: target, before: before, text: step.text)
        let transaction = try proof.transaction(lastFacts, keystrokes: keyboard?.keys)
        // Some layouts identify themselves only after the first keys.
        let inline = source.delegated && lastFacts["composition"] == nil && transaction == nil &&
            needsLiteralChoice(step.text, proof: proof, page: edited)
        if let spelling = keyboard?.composition ?? (inline ? step.text : nil) {
            let input = TaskPendingComposition(step: step, edit: proof, spelling: spelling)
            let finished = try finishComposition(input, on: edited)
            confirmLiveResult(step, original: source, finished: finished)
            return finished
        }
        // A new decision may continue an edit, never start the same
        // keystrokes over because the next frame was inconclusive.
        var readback = lastFacts["keyboardReleaseQueued"] as? Bool == true
        if transaction == nil, canRepairPhrase(step), edited.enteredSearch == nil {
            if readback, proof.delayed(on: edited) {
                edited = try refresh(edited)
                readback = false
            }
            if let joined = proof.joinedEcho(on: edited)?.value {
                let spelling = TaskSearchKeys.repair(step.text, joined: joined)
                let input = TaskPendingComposition(step: step, edit: proof, spelling: spelling)
                return try finishComposition(input, on: edited)
            }
        }
        if controller?.entry == .delegated { controller?.edits[step.text] = proof }
        let typed = try confirmEdit(proof, on: edited, allowReadback: readback)
        var finished = typed
        if let token = transaction?.finishTransaction {
            finished = try send("text-finish", ["transaction": token], from: typed)
            lastInputUnresolved = false
            if controller?.entry != .delegated || !step.submit {
                return try confirmEdit(proof, on: finished, allowReadback: false)
            }
        }
        confirmLiveResult(step, original: source, finished: finished)
        return finished
    }

    private func needsLiteralChoice(_ text: String, proof: TaskSearchEdit, page: TaskPage) -> Bool {
        page.frame.inputKeyboard?.numbered == true && TaskSearchKeys.singleWord(text)
            && proof.markedEditor(on: page) != nil
    }

    private func rememberSearchOrigin(on page: TaskPage, editor: TaskElement) {
        guard page.delegated, editor.value == "", !page.frame.visual, !page.frame.interrupted else { return }
        memory.emptySearch(on: page.frame.observation)
        controller?.preserveSearchOrigin(page)
    }

    private func edit(_ step: TaskStep, before: String, in field: TaskElement, page: TaskPage)
        throws -> (TaskPage, TaskSearchKeys?) {
        guard page.confirmedEcho == nil, page.canEditSearch(field),
              field.value == before || (before.isEmpty && !field.focused && field.state == "unknown") else {
            throw IPhoneUseError("task_query_changed", "Use before to identify the exact search text to replace")
        }
        var fields: TaskReply = ["text": step.text, "mode": before.isEmpty ? "insert" : "replace"]
        if controller?.entry == .delegated { fields["taskSearchEdit"] = true }
        let input = searchKeys(step, field: field, on: page)
        if let input {
            if case .marked = input { fields["taskSearchSpelling"] = true }
            fields["text"] = input.keys
            fields["textMethod"] = "keys"
        } else if controller != nil, field.focused, page.frame.inputKeyboard?.pinyin != true,
                  page.frame.needsLiteralSearchPaste(step.text),
           !preferSearchKeys(step, field: field, on: page) {
            fields["textMethod"] = "paste"
        }
        if field.role != "search_field", let hint = page.editingHint?.responder, field.ref == hint.ref,
           field.focused, field.identity == hint.identity, field.identity != nil {
            fields["toolbarSearchText"] = before
            if page.refinement != nil { fields["taskSearchRefinement"] = true }
        } else {
            fields["reference"] = page.frame.observation + ":" + field.ref
            fields["expectedText"] = before
        }
        let next = try send("type", fields, from: page)
        if let input { trace[trace.count - 1]["progress"] = input.progress }
        return (next, input)
    }

}

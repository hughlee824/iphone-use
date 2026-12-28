import Foundation

extension TaskPage {
    /// Losing a hardware keyboard can change focus all by itself. Require
    /// the exact submitted value and new non-keyboard content below it.
    func recoveredSubmission(_ text: String, from source: TaskPage) -> Bool {
        guard frame.stable, !frame.hasKeys, !frame.partial, !frame.visual, !frame.interrupted,
              !frame.elements.contains(where: { $0.isEditor && $0.focused }),
              let original = try? source.searchField() else { return false }
        let matches = frame.elements.filter { element in
            element.isEditor && element.value?.utf8.elementsEqual(text.utf8) == true &&
                (element.isSearch || (element.role == original.role && element.rect.matches(original.rect)))
                && frame.bounds.contains(element.center)
        }
        guard matches.count == 1, let editor = matches.first else { return false }
        let bodyStart = max(editor.box.maxY, frame.bounds.height * 0.14)
        let old = Set(source.labels.map(\.key))
        return labels.contains {
            $0.box.midY > bodyStart && $0.box.midY < frame.bounds.height * 0.88 && !$0.key.isEmpty
                && $0.key != TaskString.key(text) && !old.contains($0.key)
        }
    }

    /// An inset toolbar needs its own confirmed search action. Reading back
    /// a completed edit never grants permission to edit that field again.
    func customSearch(_ field: TaskElement) -> Bool {
        if delegated { return searchButton(field) != nil && confirmedEcho == nil }
        guard field.focused, field.role == "text_field" || field.role == "text_view",
              let hint = editingHint, hint.field.matches(field.rect),
              (hint.suggestions == nil && searchKey) || hint.toolbar == .visual || refinement != nil,
              field.state == "empty" || field.state == "nonempty",
              let submit = try? inlineButton(field), ["ax_inline", "ocr_inline"].contains(submit.source)
        else { return false }
        return true
    }

    func inlineButton(_ field: TaskElement) throws -> TaskTarget? {
        if delegated { return searchButton(field) }
        guard field.focused, field.box.midY < frame.bounds.height * 0.28 else { return nil }
        if let hint = editingHint ?? confirmedEcho, hint.toolbar != nil {
            return try visualSearchButton(field, hint: hint)
        }
        let matches = frame.elements.filter {
            !$0.disabled && $0.role == "button" && TaskTarget.isSearch($0.label)
                && $0.box.minX >= field.box.maxX - 3 && abs($0.box.midY - field.box.midY) <= 12
                && frame.bounds.contains($0.box) && clear($0.center, except: $0.ref)
        }
        let options = matches.map { TaskTarget(point: $0.center, source: "ax_inline", label: $0.label) }
        if let hit = try TaskTarget.one(options) { return hit }
        guard let hint = frame.searchHint, hint.responder?.ref == field.ref, let box = hint.submit?.cgRect,
              hint.field.matches(field.rect), searchKey else { return nil }
        let titles = try vision(wait: 0.55).lines.filter {
            $0.confidence >= 0.7 && TaskTarget.isSearch($0.text)
                && box.insetBy(dx: -4, dy: -4).contains(CGPoint(x: $0.box.midX, y: $0.box.midY))
        }
        let point = CGPoint(x: box.midX, y: box.midY)
        guard titles.count == 1, clear(point), !sponsored(box) else { return nil }
        return TaskTarget(point: point, source: "ocr_inline", label: titles[0].text)
    }

    func canEditSearch(_ editor: TaskElement) -> Bool {
        editor.role == "search_field" || customSearch(editor)
    }

    func exactSuggestion(_ step: TaskStep, editor: TaskElement, settling: inout Bool) throws -> TaskTarget? {
        guard editor.role == "search_field", !TaskTarget.sensitive(step.text) else { return nil }
        // The current responder was resolved by submissionTarget. A
        // native search glyph and title already locate the action.
        if let hit = phraseSuggestion(step.text, editor: editor) { return hit }
        guard searchKey || !frame.hasKeys else { return nil }
        let hits = frame.elements.filter {
            $0.representsRow && !$0.disabled && !$0.changesState && $0.box.minY > editor.box.maxY
                && $0.box.maxY < frame.bounds.height * 0.63 && TaskString.key($0.label) == TaskString.key(step.text)
        }
        let key = TaskString.key(step.text)
        let lines = try supportingVision(wait: 0.45, latin: TaskString.latin(step.text)).lines.filter {
            $0.box.minY > editor.box.maxY && $0.box.maxY < frame.bounds.height * 0.63
        }
        guard hits.count == 1, let row = hits.first, !sponsored(row.box) else {
            settling = hits.isEmpty && lines.filter { $0.key == key && $0.confidence >= 0.5 }.count == 1
            return nil
        }
        let points = lines.compactMap { line -> CGPoint? in
            guard row.box.insetBy(dx: -2, dy: -2).contains(line.box) else { return nil }
            guard line.confidence >= 0.7, line.key == key else { return nil }
            return CGPoint(x: line.box.midX, y: line.box.midY)
        }
        guard points.count == 1, let point = points.first, row.box.contains(point), clear(point) else { return nil }
        return TaskTarget(point: point, source: "confirmed_suggestion", label: row.label)
    }
}

extension TaskExecution {
    private func submissionTarget(_ step: TaskStep, on page: TaskPage) throws -> (TaskPage, TaskElement) {
        // A restore acknowledgement can arrive between editor snapshots.
        // The write is already proved. Reacquire only the submission target.
        do {
            return (page, try verifiedEditor(step, on: page))
        } catch {
            guard !lastInputUnresolved, let proof = controller?.edits[step.text],
                  proof.delayed(on: page) else { throw error }
            let fresh = try refresh(page)
            return (fresh, try verifiedEditor(step, on: fresh))
        }
    }

    func submit(_ step: TaskStep, on initial: TaskPage, edited: Bool) throws -> TaskPage {
        var (page, field) = try submissionTarget(step, on: initial)
        for attempt in 0...1 {
            var settling = false
            do {
                if controller != nil && !page.delegated {
                    if let button = try page.inlineButton(field) { return try tap(button, on: page) }
                    if edited, controller?.criteria.literalInput != true,
                       let row = try page.exactSuggestion(step, editor: field, settling: &settling) {
                        return try tap(row, on: page)
                    }
                    if settling && attempt == 0, field.identity != nil {
                        page = try refresh(page)
                        let live = try verifiedEditor(step, on: page)
                        guard live.identity == field.identity else { throw TaskPage.noSearch }
                        field = live
                        continue
                    }
                }
                return try submitDirectly(step, in: field, on: page)
            } catch let failure as IPhoneUseError {
                guard attempt == 0, controller != nil, field.identity != nil,
                      canRecover(failure, from: page), let next = current else { throw failure }
                let live = try verifiedEditor(step, on: next)
                guard live.identity == field.identity else { throw failure }
                field = live
                page = next
            }
        }
        throw TaskPage.noSearch
    }

    private func submitDirectly(_ step: TaskStep, in field: TaskElement, on page: TaskPage) throws -> TaskPage {
        if field.role == "search_field" || (page.delegated && page.frame.toolbarReturn?.ref == field.ref) {
            var fields: TaskReply = ["key": "return", "expectedText": step.text, "searchSubmission": true]
            if page.delegated { fields["taskSearchReturn"] = true }
            switch resultView(after: step) {
            case let .choice(lease):
                fields["taskVisualChoice"] = true
                fields["taskReviewLease"] = lease
            case .controls: fields["taskResultControls"] = true
            case nil: break
            }
            return try send("press", fields, from: page)
        }
        guard page.delegated else { throw TaskPage.noSearch }
        return try tap(page.toolbarSubmission(field), on: page)
    }

    private func verifiedEditor(_ step: TaskStep, on page: TaskPage) throws -> TaskElement {
        if let field = page.enteredSearch, field.value?.utf8.elementsEqual(step.text.utf8) == true { return field }
        if let proof = controller?.edits[step.text] {
            guard let latest = proof.echo(on: page) else { throw TaskPage.noSearch }
            return latest
        }
        guard let field = try page.searchField(), page.canEditSearch(field) || page.confirmedEcho != nil,
              field.focused, field.state == "nonempty", field.value?.utf8.elementsEqual(step.text.utf8) == true
        else { throw TaskPage.noSearch }
        return field
    }

    /// A release after Return, a dedicated Search action or a selected
    /// suggestion records dispatch. The thread judges the actual results.
    func submittedResult(_ step: TaskStep, on page: TaskPage) throws -> TaskPage? {
        guard page.delegated, let action = trace.last,
              action["op"] as? String == "press" || action["op"] as? String == "tap",
              consumeRelease(on: page) else { return nil }
        submitted = step.text
        controller?.issued.insert(step.text)
        controller?.composition = nil
        trace[trace.count - 1]["progress"] = "search_submitted"
        if page.frame.visualReview == true {
            // The image-only observer already covered a loading surface.
            // Older hosts can still return a structural receipt.
            if page.frame.visual { return page }
            if page.frame.hasKeys || (try? page.vision(wait: 0).headerWithoutBody) == true {
                return try refresh(page, for: .decision)
            }
            return page
        }
        if TaskLiveResults(page, query: step.text) != nil { return page }
        if page.frame.hasKeys || page.frame.searchEcho != nil { return try refresh(page) }
        if page.waitingForBody(of: step.text) { return try refresh(page, for: .searchResult) }
        return page
    }

    func waitForResults(_ step: TaskStep, from source: TaskPage, on page: TaskPage) throws -> TaskPage {
        guard controller != nil, step.submit else { return page }
        var result = page
        if result.frame.hasKeys || (try? result.searchField())?.focused == true {
            if controller?.entry == .delegated,
               TaskLiveResults.appeared(since: source, on: page, query: step.text) { return page }
            result = try refresh(result)
            if controller?.entry == .delegated, let latest = TaskLiveResults(result, query: step.text),
               latest.editor == (try? page.searchField())?.identity {
                return result
            }
            guard !result.frame.hasKeys, (try? result.searchField())?.focused != true else {
                throw IPhoneUseError("task_search_pending", "Editor still open. Check results without resubmitting.")
            }
        }
        // A standalone submit ends with the verified query. Only wait when
        // a local continuation or the delegate needs the results.
        guard planner != nil || pending.count > 1 else { return result }
        // A keyboard can disappear before anything is rendered in the body.
        // Let the next action or the caller see the results. Never resubmit.
        for _ in 0..<2 {
            guard result.waitingForBody(of: step.text) else { break }
            result = try refresh(result)
            guard result.showsQuery(step.text) else {
                throw IPhoneUseError("task_query_changed", "Confirm the current results without repeating the query")
            }
        }
        return result
    }
}

extension TaskPage {
    /// Confirmation needs evidence of the query, not one editable AX target.
    /// Conflicting values or multiple live responders cannot supply that evidence.
    func confirmsSearch(_ submitted: String) throws -> Bool {
        let key = TaskString.key(submitted)
        do {
            if let value = try searchField()?.value, !value.isEmpty { return TaskString.key(value) == key }
        } catch {
            let fields = frame.elements.filter { $0.isEditor && !$0.disabled }
            guard !frame.hasKeys, !fields.contains(where: \.focused),
                  fields.allSatisfy({ $0.value?.isEmpty != false || TaskString.key($0.value ?? "") == key })
            else { return false }
        }
        return try vision().lines.contains {
            $0.box.midY < frame.bounds.height * 0.20 && $0.key == key
        }
    }

    func showsQuery(_ submitted: String) -> Bool {
        guard !frame.hasKeys, let field = try? searchField(), !field.focused,
              let value = field.value else { return false }
        return TaskString.key(value) == TaskString.key(submitted)
    }

    func waitingForBody(of query: String) -> Bool {
        guard showsQuery(query), let field = try? searchField() else { return false }
        let bounds = frame.bounds
        let start = max(field.box.maxY, bounds.minY + 0.14 * bounds.height)
        let end = bounds.maxY - 0.12 * bounds.height
        guard start < end else { return false }
        let body = start..<end
        guard !labels.contains(where: { body.contains($0.box.midY) }) else { return false }
        // A result or a no-matches message may exist only in the image.
        guard let image = try? vision(wait: 0.25) else { return false }
        return !image.lines.contains { body.contains($0.box.midY) }
    }
}

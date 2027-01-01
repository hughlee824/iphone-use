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

    func inlineButton(_ field: TaskElement) throws -> TaskTarget? {
        guard field.focused, field.box.midY < frame.bounds.height * 0.28 else { return nil }
        if let button = searchButton(field) { return button }
        let matches = frame.elements.filter {
            $0.role == "button" && TaskTarget.isSearch($0.label)
                && $0.box.minX >= field.box.maxX - 3 && abs($0.box.midY - field.box.midY) <= 12
                && frame.bounds.contains($0.box)
        }
        let options = matches.map { TaskTarget(point: $0.center, source: "ax_inline", label: $0.label) }
        return try TaskTarget.one(options)
    }

}

extension TaskExecution {
    func submit(_ step: TaskStep, on page: TaskPage) throws -> TaskPage {
        // The query has already supplied its text and submit policy. A visible
        // inline action can implement a custom editor. Never make a Return
        // command depend on finding the same AX value for a second time.
        if page.frame.searchReturnEditor == nil, let field = try? page.searchField(),
           field.role != "search_field" {
            if let button = try? page.inlineButton(field) { return try tap(button, on: page) }
        }
        var fields: TaskReply = ["key": "return", "expectedText": step.text, "searchSubmission": true]
        if controller != nil { fields["taskSearchReturn"] = true }
        switch resultView(after: step) {
        case let .choice(lease):
            fields["taskVisualChoice"] = true
            fields["taskReviewLease"] = lease
        case .controls: fields["taskResultControls"] = true
        case nil: break
        }
        return try send("press", fields, from: page)
    }

    /// A release after Return or a dedicated Search action records
    /// dispatch. The thread judges the actual results.
    func submittedResult(_ step: TaskStep, on page: TaskPage) throws -> TaskPage? {
        guard let action = trace.last,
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
        // Live results can coexist with an active keyboard. Let the next
        // lookup consume this observation and read again only for missing content.
        return try firstResultIfNeeded(step, on: page)
    }

    func firstResultIfNeeded(_ step: TaskStep, on page: TaskPage) throws -> TaskPage {
        if pending.count == 1, planner != nil, TaskLiveResults(page, query: step.text) == nil,
           page.waitingForBody(of: step.text) { return try refresh(page, for: .searchResult) }
        return page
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

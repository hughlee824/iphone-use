import Foundation

extension TaskExecution {
    /// An in-document filter is live. Return would often advance to the
    /// next occurrence or leave the field, so it is not part of this intent.
    func useFind(_ bar: TaskDocumentControls.Bar, on source: TaskPage, trail: TaskLocation) throws -> TaskPage {
        var page = source
        let text = trail.request.text
        if bar.text == nil, bar.count != nil, inspectDocument(source, trail: trail, bar: bar).hit != nil {
            trail.path.append("visible_match")
        } else if let existing = bar.field?.completeValue, !bar.empty,
                  TaskString.key(existing) == TaskString.key(text) {
            trail.path.append("reuse")
        } else {
            if let field = bar.field, !field.focused, page.needsSearchFocus(at: field.center, openBar: true) {
                page = try useDocumentTarget(page.focusTarget(field), on: page, via: "focus", trail: trail)
                if lastInputUnresolved { return page }
            }
            let mode = bar.empty && bar.text != nil ? "insert" : "replace"
            let edit = try TaskStep(["op": "type", "text": text, "mode": mode])
            page = try executeCommand(edit, on: page)
            trail.path.append(bar.empty ? "enter" : "replace")
            trail.saw(page)
            if lastInputUnresolved { return page }
        }
        return try readMatch(page, trail: trail)
    }

    private func readMatch(_ source: TaskPage, trail: TaskLocation) throws -> TaskPage {
        var page = source
        var landed = findLanding(page, trail: trail)
        // The counter and keyboard often update before the body jumps.
        // Consume a new view locally, without retyping or advancing the result.
        if landed.passage.hit == nil, landed.bar?.noResult != true {
            page = try updateDocument(page, trail: trail)
            landed = findLanding(page, trail: trail)
        }
        if landed.passage.hit == nil, landed.bar?.noResult == true {
            trail.reason = "no_matches_shown"
            return page
        }
        if landed.passage.hit == nil, let bar = landed.bar, bar.hasOtherResults, let next = bar.next {
            // A match can be hidden or in a different pane. Try a distinct
            // occurrence, then let the thread choose another route if needed.
            page = try useDocumentTarget(next, on: page, via: "next", trail: trail)
            if lastInputUnresolved { return page }
            landed = findLanding(page, trail: trail)
        }
        if landed.passage.hasContext { return page }
        guard landed.passage.hit != nil || landed.bar?.count != nil else {
            trail.reason = "find_landing"
            return page
        }
        if let close = landed.bar?.close {
            page = try useDocumentTarget(close, on: page, via: "close", trail: trail)
            if lastInputUnresolved { return page }
            if inspectDocument(page, trail: trail).hasContext { return page }
        }
        return try readAround(page, trail: trail)
    }

    private func findLanding(_ page: TaskPage, trail: TaskLocation)
        -> (bar: TaskDocumentControls.Bar?, passage: TaskPassage) {
        let image = documentImage(page)
        let bar = TaskDocumentControls(page, image: image, openedFind: true).bar
        if let count = bar?.count { trail.counters[page.frame.observation] = count }
        return (bar, inspectDocument(page, trail: trail, bar: bar))
    }

    func documentImage(_ page: TaskPage) -> TaskVision? {
        page.availableVision ?? (try? page.vision(wait: 0.7))
    }

    @discardableResult
    func inspectDocument(_ page: TaskPage, trail: TaskLocation, bar: TaskDocumentControls.Bar? = nil,
                         outline: Bool = false) -> TaskPassage {
        let image = documentImage(page)
        let passage = TaskPassage(page, image: image, terms: trail.terms, bar: bar, outline: outline)
        let id = page.frame.observation
        if let hit = passage.hit, !outline, passage.entry == nil {
            trail.matches[String(hit.text.prefix(160))] = id
            trail.reason = passage.hasContext ? "passage" : "near_match"
            retainDocument(page, image: image, kind: trail.reason)
        } else if outline || passage.offersNavigation || passage.entry != nil {
            trail.headings = passage.headings
            trail.reason = "outline"
            retainDocument(page, image: image, kind: "outline")
        }
        return passage
    }

    private func retainDocument(_ page: TaskPage, image: TaskVision?, kind: String) {
        memory.collect(page, vision: image, terms: [])
        memory.landmark(page.frame.observation, kind: kind)
        controller?.preserveDocument(page, passage: kind != "outline")
    }

    /// A caption or clipped heading can be the only exact occurrence.
    /// Keep it and the adjacent body together for a single model decision.
    func readAround(_ source: TaskPage, trail: TaskLocation) throws -> TaskPage {
        trail.path.append("context")
        let step = try TaskStep(["op": "read", "limit": 1], continuous: true)
        let page = try read(step, on: source)
        trail.saw(page)
        if page !== source {
            retainDocument(page, image: documentImage(page), kind: "context")
            trail.reason = "context"
        }
        return page
    }
}

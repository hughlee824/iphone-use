import Foundation

/// One delegated content lookup. Only the trace and evidence survive it.
/// Every control belongs to the current frame. A match is a place to read,
/// neither proof of the answer nor a reason to replay an action.
final class TaskLocation {
    let request: TaskStep
    var terms: [String] { [request.text] + request.terms }
    var observations: [String] = []
    var path: [String] = []
    var matches: [String: String] = [:]
    var counters: [String: String] = [:]
    var menuStates: [String: String] = [:]
    var headings: [String] = []
    var reason = "review"

    init(_ step: TaskStep) { request = step }

    func saw(_ page: TaskPage) {
        let id = page.frame.observation
        if observations.last != id { observations.append(id) }
    }

    func recordMenu(_ state: TaskDocumentControls.MenuState, on page: TaskPage) {
        menuStates[page.frame.observation] = String(state.description.prefix(120))
    }

    var summary: TaskReply {
        var report: TaskReply = ["location": request.text, "route": path, "observations": observations,
                                 "observed": matches, "pausedFor": reason]
        if !headings.isEmpty { report["headings"] = Array(headings.prefix(12)) }
        if !counters.isEmpty { report["resultCounters"] = counters }
        if !menuStates.isEmpty { report["menuStates"] = menuStates }
        return report
    }
}

extension TaskExecution {
    func locate(_ step: TaskStep, on source: TaskPage) throws -> TaskPage {
        let trail = TaskLocation(step)
        defer { controller?.reading.append(trail.summary) }
        var page = source
        trail.saw(page)
        // A visual reading receipt can already contain the passage. Promote
        // to an actionable frame only when we actually need navigation.
        if page.frame.visual {
            let passage = inspectDocument(page, trail: trail)
            if passage.hasContext { return page }
            page = try full(page)
            trail.saw(page)
        }
        return try locateOnDocument(page, trail: trail)
    }

    private func locateOnDocument(_ source: TaskPage, trail: TaskLocation) throws -> TaskPage {
        var page = source
        var controls = documentControls(page)
        if !controls.hasChoices, controls.bar == nil, !page.frame.stable,
           page.availableVision?.headerWithoutBody == true {
            page = try updateDocument(page, trail: trail)
            controls = documentControls(page)
        }
        if let bar = controls.bar { return try useFind(bar, on: page, trail: trail) }
        if let visible = try useVisiblePassage(page, trail: trail) { return visible }
        if let entry = controls.entry {
            if entry.0 == .menu, let state = controls.menuState {
                return try openDocumentMenu(entry.1, state: state, on: page, trail: trail)
            }
            return try followDocument(entry, on: page, trail: trail)
        }
        if controls.hasChoices || trail.reason == "outline" { return page }
        return try scanDocument(page, trail: trail)
    }

    private func scanDocument(_ page: TaskPage, trail: TaskLocation) throws -> TaskPage {
        trail.path.append("scan")
        var scan = try TaskStep(["op": "read", "terms": trail.terms, "limit": trail.request.limit], continuous: true)
        scan.locatingPassage = true
        let result = try read(scan, on: page)
        trail.saw(result)
        let end = inspectDocument(result, trail: trail)
        if let heading = end.entry, !result.frame.visual, !lastInputUnresolved {
            return try openHeading(heading, on: result, trail: trail)
        }
        return result
    }

    private func followDocument(_ entry: (TaskDocumentControls.Tool, TaskTarget), on page: TaskPage,
                                trail: TaskLocation) throws -> TaskPage {
        let (tool, target) = entry
        let next = try useDocumentTarget(target, on: page, via: tool.rawValue, trail: trail)
        if lastInputUnresolved { return next }
        switch tool {
        case .find:
            var editor = next
            var bar = documentControls(editor, opened: true).bar
            if bar == nil {
                editor = try updateDocument(next, trail: trail)
                bar = documentControls(editor, opened: true).bar
            }
            guard let bar else {
                trail.reason = "find_surface"
                return editor
            }
            return try useFind(bar, on: editor, trail: trail)
        case .outline:
            let outline = inspectDocument(next, trail: trail, outline: true)
            if let link = outline.entry { return try openHeading(link, on: next, trail: trail) }
            return next
        default: return next
        }
    }

    private func openDocumentMenu(_ target: TaskTarget, state: TaskDocumentControls.MenuState,
                                  on page: TaskPage, trail: TaskLocation) throws -> TaskPage {
        let initial = trail.menuStates.isEmpty
        trail.recordMenu(state, on: page)
        if initial, state.displayed(beside: target.point, on: page) {
            // Consume the transition locally. Resolve the entire new surface,
            // including a passage or a direct find tool, not the old point.
            return try locateOnDocument(updateDocument(page, trail: trail), trail: trail)
        }
        let next = try useDocumentTarget(target, on: page, via: "menu", trail: trail)
        if lastInputUnresolved { return next }
        return try followMenu(next, from: state, trail: trail)
    }

    private func followMenu(_ next: TaskPage, from initial: TaskDocumentControls.MenuState?,
                            trail: TaskLocation) throws -> TaskPage {
        var page = next
        var options = documentControls(page, menu: true)
        if let landing = try menuLanding(options, on: page, trail: trail) { return landing }
        if options.entry?.0 == .menu || !page.frame.stable {
            // The launcher may be visible before the menu items arrive.
            page = try updateDocument(page, trail: trail)
            options = documentControls(page, menu: true)
            if let landing = try menuLanding(options, on: page, trail: trail) { return landing }
        }
        // A different document mode can have its own launcher. Open that
        // surface once, from its own observation. Leave cycles to the planner.
        if let initial, let current = options.menuState, current.newMode(after: initial),
           let launcher = options.target(.menu) {
            let opened = try useDocumentTarget(launcher, on: page, via: "menu", trail: trail)
            if lastInputUnresolved { return opened }
            return try followMenu(opened, from: nil, trail: trail)
        }
        trail.reason = "document_menu"
        return page
    }

    private func menuLanding(_ options: TaskDocumentControls, on page: TaskPage,
                             trail: TaskLocation) throws -> TaskPage? {
        if let bar = options.bar { return try useFind(bar, on: page, trail: trail) }
        if let choice = options.entry, choice.0 != .menu {
            return try followDocument(choice, on: page, trail: trail)
        }
        if let state = options.menuState { trail.recordMenu(state, on: page) }
        return try useVisiblePassage(page, trail: trail)
    }

    private func useVisiblePassage(_ page: TaskPage, trail: TaskLocation) throws -> TaskPage? {
        let passage = inspectDocument(page, trail: trail)
        if passage.hasContext { return page }
        if let heading = passage.entry { return try openHeading(heading, on: page, trail: trail) }
        if passage.hit != nil { return try readAround(page, trail: trail) }
        return nil
    }

    func documentControls(_ page: TaskPage, menu: Bool = false, opened: Bool = false) -> TaskDocumentControls {
        let controls = TaskDocumentControls(page, inMenu: menu, openedFind: opened)
        if controls.bar != nil || controls.entry?.0 == .find || (!menu && controls.hasChoices) { return controls }
        let combined = TaskDocumentControls(page, image: documentImage(page), inMenu: menu, openedFind: opened)
        if opened, combined.bar == nil, let quick = page.quickCaptions(wait: 0.25) {
            return TaskDocumentControls(page, image: quick, openedFind: true)
        }
        return combined
    }

    func useDocumentTarget(_ target: TaskTarget, on page: TaskPage, via name: String,
                           trail: TaskLocation) throws -> TaskPage {
        let next = try tap(target, on: page)
        trail.path.append(name)
        trail.saw(next)
        controller?.browse.reset()
        return next
    }

    func updateDocument(_ page: TaskPage, trail: TaskLocation) throws -> TaskPage {
        let refreshed = try refresh(page, for: .decision)
        trail.path.append("refresh")
        trail.saw(refreshed)
        return refreshed
    }

    private func openHeading(_ target: TaskTarget, on page: TaskPage, trail: TaskLocation) throws -> TaskPage {
        let opened = try useDocumentTarget(target, on: page, via: "heading", trail: trail)
        if lastInputUnresolved { return opened }
        let passage = inspectDocument(opened, trail: trail)
        if passage.hasContext || passage.offersNavigation { return opened }
        return try readAround(opened, trail: trail)
    }
}

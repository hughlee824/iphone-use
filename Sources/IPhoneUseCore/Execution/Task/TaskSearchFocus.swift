import Foundation

extension TaskExecution {
    func focusRefinement(_ item: TaskElement, on page: TaskPage) throws -> TaskPage {
        do {
            return try focusToolbar(item, on: page)
        } catch let failure as IPhoneUseError {
            guard let fresh = current, canRecover(failure, from: page),
                  let prior = submitted, !prior.isEmpty, controller?.issued.contains(prior) == true,
                  item.value?.utf8.elementsEqual(prior.utf8) == true, let identity = item.identity,
                  !fresh.frame.hasKeys,
                  let field = try fresh.searchField(), !field.focused, field.role == item.role,
                  field.identity == identity,
                  field.value?.utf8.elementsEqual(prior.utf8) == true,
                  fresh.clear(field.center, except: field.ref) else { throw failure }
            return try focusToolbar(field, on: fresh)
        }
    }

    private func focusToolbar(_ item: TaskElement, on page: TaskPage) throws -> TaskPage {
        let target = TaskTarget(point: item.center, source: "ax", label: item.label)
        let focused = try tap(target, on: page)
        if bindRefinement(item, on: focused) { return focused }
        let landed = try confirmTransition(from: page, to: focused, target: target)
        if landed !== focused { _ = bindRefinement(item, on: landed) }
        return landed
    }

    /// An attached keyboard can leave the software keys hidden. The newly
    /// focused toolbar must still contain this task's exact submitted query.
    /// Never bind an arbitrary prefilled editor or reuse the focus tap target.
    private func bindRefinement(_ item: TaskElement, on page: TaskPage) -> Bool {
        let fresh = page.frame
        // The device already bound this receipt to the app and display.
        // An expanding editor can change its bounds or AX representation.
        guard page.delegated, let prior = submitted, controller?.issued.contains(prior) == true,
              item.value == prior, let hint = fresh.searchEcho, let field = hint.responder,
              field.value?.utf8.elementsEqual(prior.utf8) == true else { return false }
        page.refinement = hint
        lastInputUnresolved = false
        return true
    }

    /// Some editors relocate as the toolbar expands. Acquire the actual
    /// first responder before sending a sequence of keystrokes. The native
    /// editor transaction still verifies the value immediately before input.
    func readyToEdit(_ field: TaskElement, on source: TaskPage) throws -> (TaskPage, TaskElement) {
        guard controller != nil, field.role == "search_field", !field.focused,
              let identity = field.identity else { return (source, field) }
        var page = source
        for attempt in 0...1 {
            guard let editor = try page.searchField(), editor.identity == identity,
                  editor.role == field.role else { throw TaskPage.noSearch }
            if editor.focused { return (page, editor) }
            guard page.clear(editor.center, except: editor.ref) else { throw TaskTarget.unsafe }
            let target = TaskTarget(point: editor.center, source: "search_focus", label: editor.label)
            do {
                let result = try tap(target, on: page)
                return try focusedSearch(identity, on: result)
            } catch let error as IPhoneUseError {
                guard attempt == 0, canRecover(error, from: page), let fresh = current else { throw error }
                page = fresh
            }
        }
        throw TaskPage.noSearch
    }

    private func focusedSearch(_ identity: String, on initial: TaskPage) throws -> (TaskPage, TaskElement) {
        var page = initial
        for attempt in 0...1 {
            if let editor = try page.searchField(), editor.role == "search_field", editor.focused {
                // Expanding a search bar can create a different AX object.
                // Bind the uniquely focused empty search on the new page.
                // Its own reference and current value will source the edit.
                let expanded = page.delegated && !lastInputUnresolved && editor.value == ""
                guard expanded || editor.identity == identity else { throw TaskPage.noSearch }
                if editor.state == "nonempty" || editor.state == "empty" {
                    lastInputUnresolved = false
                    return (page, editor)
                }
            }
            if attempt == 0 { page = try refresh(page) }
        }
        throw IPhoneUseError("task_focus_unconfirmed", "Inspect the active search field before typing")
    }
}

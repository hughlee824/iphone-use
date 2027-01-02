import Foundation

extension TaskPage {
    /// Choose a focus tap only for a semantic lookup. A keyboard with no reported
    /// responder still allows direct input. Duplicate AX paths can share a point.
    func needsSearchFocus(at point: CGPoint, openBar: Bool = false) -> Bool {
        var elsewhere = false
        for item in frame.elements where item.focused && item.isEditor {
            if item.box.contains(point) { return false }
            elsewhere = true
        }
        return elsewhere || (!openBar && !hasKeyboardEvidence && !enteredSearchBar)
    }
}

extension TaskExecution {
    /// Focusing is part of resolving a semantic query. Once the tap is
    /// released, send the edit to the keyboard on the new observation.
    /// The old AX number never addresses that observation.
    func readyToEdit(_ field: TaskElement?, on page: TaskPage) throws -> (TaskPage, TaskElement?) {
        guard let field, !field.focused, page.needsSearchFocus(at: field.center) else {
            return (page, field)
        }
        let result: TaskPage
        do {
            result = try tap(page.focusTarget(field), on: page)
        } catch let error as IPhoneUseError {
            guard canRecover(error, from: page), let fresh = current else { throw error }
            guard let live = fresh.searchEditorHint else {
                if fresh.hasKeyboardEvidence { return (fresh, nil) }
                throw error
            }
            if live.focused || !fresh.needsSearchFocus(at: live.center) { return (fresh, live) }
            result = try tap(fresh.focusTarget(live), on: fresh)
        }
        let editor = try? result.searchField()
        if editor?.focused == true { lastInputUnresolved = false }
        return (result, editor)
    }
}

import Foundation

extension TaskExecution {
    /// Focusing is part of resolving a semantic query. Once the tap is
    /// released, send the edit to the keyboard on the new observation.
    /// The old AX number never addresses that observation.
    func readyToEdit(_ field: TaskElement, on page: TaskPage) throws -> (TaskPage, TaskElement) {
        guard controller != nil, !field.focused else { return (page, field) }
        let result: TaskPage
        do {
            result = try tap(page.focusTarget(field), on: page)
        } catch let error as IPhoneUseError {
            guard canRecover(error, from: page), let fresh = current,
                  let live = try fresh.searchField() else { throw error }
            if live.focused { return (fresh, live) }
            result = try tap(fresh.focusTarget(live), on: fresh)
        }
        let editor = try? result.searchField()
        if editor?.focused == true { lastInputUnresolved = false }
        result.focusRequested = true
        return (result, editor ?? field)
    }
}

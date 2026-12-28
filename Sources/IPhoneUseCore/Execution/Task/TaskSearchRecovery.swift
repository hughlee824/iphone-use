import Foundation

extension TaskExecution {
    /// Only a preflight refusal can lead here. Recompute a unique, current
    /// target from the semantic request. A changed scope still needs a decision.
    func afterRefusedTap(_ error: IPhoneUseError, on page: TaskPage) throws -> TaskPage {
        guard controller != nil, canRecover(error, from: page), let fresh = current,
              fresh.controlRestoredAfter == .refused ||
                (lastFacts["sourceObservationID"] as? String == page.frame.observation &&
                 lastFacts["controlAvailable"] as? Bool == true),
              lastFacts["sessionClosing"] as? Bool == false else { throw error }
        try validate(fresh)
        return fresh
    }

    func openSearch(_ entry: TaskTarget, on page: TaskPage) throws -> TaskPage {
        let scoped = entry.source == "scoped_search"
        if controller != nil, !page.delegated, !scoped { try page.checkScope(of: entry) }
        let after: TaskPage
        do {
            after = try tap(entry, on: page)
        } catch let refusal as IPhoneUseError {
            let fresh = try afterRefusedTap(refusal, on: page)
            if !scoped, controller?.criteria.scopeTitle == nil,
               let field = try fresh.searchField(), field.role == "search_field",
               field.focused, field.state == "empty" {
                if let controller { try requireContext(controller.gate, on: fresh) }
                return fresh
            }
            let rebound = try scoped ? fresh.scopedEntry(controller?.criteria ?? TaskCriteria()) : fresh.searchEntry()
            guard !fresh.frame.hasKeys, fresh.frame.searchHint == nil,
                  try fresh.searchField() == nil, let target = rebound,
                  TaskString.key(entry.label) == TaskString.key(target.label) else { throw refusal }
            if let controller, completed.isEmpty {
                try controller.start?.verifyDestination(fresh)
                try requireContext(controller.gate, on: fresh)
            }
            if !page.delegated, !scoped { try fresh.checkScope(of: target) }
            let result = try tap(target, on: fresh)
            return try confirmTransition(from: fresh, to: result, target: target)
        }
        return try confirmTransition(from: page, to: after, target: entry)
    }

    func chooseSuggestion(_ hit: TaskTarget, for step: TaskStep, on page: TaskPage) throws -> TaskPage {
        // The caller checks the resulting query. A selected suggestion
        // need not replace the rest of the screen or dismiss the keyboard.
        do {
            return try tap(hit, on: page)
        } catch let refusal as IPhoneUseError {
            let fresh = try afterRefusedTap(refusal, on: page)
            guard let old = try page.searchField(), let live = try fresh.searchField(),
                  live.focused, old.focused, let identity = old.identity, identity == live.identity,
                  old.value == live.value, old.state == live.state, old.role == live.role,
                  let target = try fresh.suggestion(step),
                  TaskString.key(hit.label) == TaskString.key(target.label) else { throw refusal }
            return try tap(target, on: fresh)
        }
    }
}

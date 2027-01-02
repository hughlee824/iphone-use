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
        let after: TaskPage
        do {
            after = try tap(entry, on: page)
        } catch let refusal as IPhoneUseError {
            let fresh = try afterRefusedTap(refusal, on: page)
            // An entry seen in the screenshot can become a real editor in the
            // refreshed tree. Let beginQuery handle focus and editing once.
            let editor = fresh.searchEditorHint
            let preferred = pending.first.flatMap { fresh.preferredEntry(for: $0) }
            if editor != nil || fresh.hasKeyboardEvidence, !scoped, controller?.criteria.scopeTitle == nil {
                if let controller { try requireContext(controller.gate, on: fresh) }
                if let preferred, fresh.needsSearchFocus(at: preferred.point) {
                    return try focusSearchEntry(preferred, on: fresh)
                }
                return fresh
            }
            let rebound = try scoped ? fresh.scopedEntry(controller?.criteria ?? TaskCriteria())
                : preferred ?? fresh.searchEntry()
            guard !fresh.frame.hasKeys, fresh.frame.searchHint == nil,
                  editor == nil, let target = rebound,
                  TaskString.key(entry.label) == TaskString.key(target.label) else { throw refusal }
            if let controller, completed.isEmpty {
                try controller.start?.verifyDestination(fresh)
                try requireContext(controller.gate, on: fresh)
            }
            return try focusSearchEntry(target, on: fresh)
        }
        return try confirmTransition(from: page, to: after, target: entry)
    }

    private func focusSearchEntry(_ target: TaskTarget, on page: TaskPage) throws -> TaskPage {
        let result = try tap(target, on: page)
        return try confirmTransition(from: page, to: result, target: target)
    }
}

import Foundation

/// A decision can disambiguate two visible controls with the same name. This
/// selector is accepted only as the first step of a correction, never as a
/// future-page address. The host still receives a fresh screenshot-bound tap.
extension TaskPage {
    func selection(_ step: TaskStep, decision: TaskFrame?) throws -> TaskTarget {
        let reference = try ObservationReference(step.text)
        guard !frame.visual, let index = reference.node else { throw TaskTarget.missing }
        let key = "e\(index + 1)"
        let item: TaskElement
        if reference.observation == frame.observation {
            guard let found = frame.elements.first(where: { $0.ref == key }) else { throw TaskTarget.missing }
            item = found
        } else if delegated {
            guard let decision, reference.observation == decision.observation else { throw TaskTarget.missing }
            return try currentSelection(step, key: key, viewed: decision)
        } else {
            // A concurrent refresh invalidated the old element reference.
            // Re-identify a named control in the live tree. The old reference
            // only retrieves the description. Never dispatch it on a new lease.
            guard let decision, decision.observation == reference.observation, frame.bundle != nil,
                  frame.bundle == decision.bundle, decision.display == frame.display,
                  frame.screen.matches(decision.screen), !frame.interrupted,
                  decision.axLease?.isEmpty == false, frame.axLease?.isEmpty == false,
                  let old = decision.elements.first(where: { $0.ref == key }), !old.disabled,
                  !old.changesState, !old.label.isEmpty, let identity = old.identity else { throw TaskTarget.missing }
            let matches = frame.elements.filter { $0.identity == identity }
            // On the original connection a named control can move during
            // layout. Bind its new point only if all current aliases agree.
            guard let found = matches.first,
                  frame.axLease == decision.axLease || found.rect.matches(old.rect),
                  matches.allSatisfy({
                      $0.role == old.role && $0.label == old.label && $0.identifier == old.identifier
                          && $0.value == old.value && $0.rect.matches(found.rect) && !$0.disabled && !$0.changesState
                  })
            else { throw TaskTarget.missing }
            item = found
        }
        if delegated {
            guard !item.disabled, !item.directInput, navigableIdentifier(item),
                  let hit = try nativeTarget([item], step: step) else { throw TaskTarget.unsafe }
            return TaskTarget(point: hit.point, source: "current_selection", label: hit.label)
        }
        guard !item.changesState, !item.disabled, !item.header(in: frame.bounds), !item.isEditor,
              !item.label.isEmpty, !sponsored(item.box), item.box.height < frame.bounds.height * 0.65,
              item.representsRow || ["button", "link", "text", "tab", "static_text"].contains(item.role),
              let target = try nativeTarget([item], step: step)
        else { throw TaskTarget.unsafe }
        return TaskTarget(point: target.point, source: "current_selection", label: target.label)
    }

    private func currentSelection(_ step: TaskStep, key: String, viewed: TaskFrame) throws -> TaskTarget {
        guard frame.bundle != nil, frame.bundle == viewed.bundle, frame.display == viewed.display,
              frame.screen.matches(viewed.screen), !frame.interrupted,
              let old = viewed.elements.first(where: { $0.ref == key }),
              !old.disabled, !old.directInput, navigable(old) else { throw TaskTarget.missing }
        let matches = frame.elements.filter { live in
            guard !live.disabled, !live.directInput, navigable(live), navigableIdentifier(live) else {
                return false
            }
            if !old.label.isEmpty { return TaskString.key(old.label) == TaskString.key(live.label) }
            return !old.identifier.isEmpty && old.identifier == live.identifier && old.role == live.role
        }
        let same = matches.filter { old.identity != nil && old.identity == $0.identity }
        let candidates = same.isEmpty ? matches : same
        let local = viewed.digest == frame.digest ? candidates.filter { $0.box.contains(old.center) } : []
        if let live = try nativeTarget(local.isEmpty ? candidates : local, step: step) {
            return TaskTarget(point: live.point, source: "current_selection", label: live.label)
        }
        return try liveCaption(old.label)
    }
}

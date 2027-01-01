import Foundation

extension TaskPage {
    /// A selected element is already the caller's choice. Resolve its center
    /// once. A newer observation may provide the same object on the same AX
    /// connection, but a similarly named row cannot replace the selection.
    func selection(_ step: TaskStep, decision: TaskFrame?) throws -> TaskTarget {
        let reference = try ObservationReference(step.text)
        guard let index = reference.node else { throw TaskTarget.missing }
        let key = "e\(index + 1)"
        let items: [TaskElement]
        if reference.observation == frame.observation {
            items = frame.elements.filter { $0.ref == key }
        } else {
            guard let decision, decision.observation == reference.observation,
                  frame.display == decision.display, frame.screen.matches(decision.screen),
                  let lease = frame.axLease, lease == decision.axLease, frame.bundle == decision.bundle,
                  let identity = decision.elements.first(where: { $0.ref == key })?.identity
            else { throw TaskTarget.missing }
            items = frame.elements.filter { $0.identity == identity }
        }
        guard let target = try TaskTarget.one(items.map({
            TaskTarget(point: $0.center, source: "current_selection", label: $0.label)
        })) else { throw TaskTarget.missing }
        return target
    }
}

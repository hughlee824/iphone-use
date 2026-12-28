import Foundation

/// A control name can describe what a *later* screen does. A speculative
/// route cannot decide that. The current thread can identify a control as
/// navigation after seeing the page. Keep the name only for this next step,
/// never a point, AX reference or a permission for a subsequent screen.
struct TaskNavigationDecision {
    private let name: String

    init?(_ step: TaskStep?, on page: TaskPage) {
        guard page.delegated, let step else { return nil }
        let label: String
        switch step.kind {
        case .select:
            guard let chosen = page.frame.elements.first(where: {
                page.frame.observation + ":" + $0.ref == step.text
            }), !chosen.directInput else { return nil }
            label = chosen.label
        case .navigate, .point, .choose: label = step.text
        default: return nil
        }
        name = TaskString.key(label)
        guard !name.isEmpty else { return nil }
    }

    func names(_ title: String) -> Bool { TaskString.key(title) == name }
}

extension TaskPage {
    func navigable(_ item: TaskElement) -> Bool {
        if !item.changesState { return true }
        return delegated && !item.directInput && reviewedNavigation?.names(item.label) == true
    }

    func navigableIdentifier(_ item: TaskElement) -> Bool {
        !TaskTarget.sensitive(item.identifier) ||
            (delegated && !item.directInput && reviewedNavigation?.names(item.label) == true)
    }

    func navigableTitle(_ title: String) -> Bool {
        !TaskTarget.sensitive(title) || (delegated && reviewedNavigation?.names(title) == true)
    }

    var navigationQuestion: IPhoneUseError {
        guard delegated else { return TaskTarget.unsafe }
        return IPhoneUseError("task_navigation_review", """
            No tap was sent. Inspect the control in context. If it only opens the requested view, \
            choose navigate with its exact name or select its current reference. Do not commit a change.
            """)
    }
}

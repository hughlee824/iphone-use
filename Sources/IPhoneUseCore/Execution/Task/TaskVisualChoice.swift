import Foundation

extension TaskStep {
    var requiresVisualChoice: Bool { kind == .choose && first && resultKind == .article }
}

extension TaskExecution {
    /// Labels and exact follow-up queries stay on the local path. A
    /// choice that needs the contents or media type of a result can be
    /// considered by the same thread while the device locates controls.
    func resultView(after step: TaskStep) -> TaskResultView? {
        guard let controller,
              step.kind == .query, step.submit, pending.first?.kind == .query, pending.first?.text == step.text,
              controller.criteria.scopeTitle == nil, controller.composition == nil else { return nil }
        // Known labels and rewrites need a single paired observation in
        // any session. Only an independent planner can consume a visual lease.
        let canReview = controller.standalone && controller.entry == .delegated
        if let next = pending.dropFirst().first {
            if next.kind == .locate { return .controls }
            if next.kind == .choose {
                return canReview && next.requiresVisualChoice ? .choice(lease) : .controls
            }
            return next.kind == .query && next.before == step.text ? .controls : nil
        }
        let select = memory.items != nil || [.images, .review].contains(controller.criteria.kind)
        return canReview && select ? .choice(lease) : nil
    }

    /// A read has no input to replay. If transport failed before delivery,
    /// use one ordinary observation with the original display as context.
    /// A returned page belongs to the normal foreground and recovery path.
    func planningView(after page: TaskPage, for purpose: TaskReadPurpose = .decision) throws -> TaskPage {
        do {
            return try refresh(page, for: purpose)
        } catch {
            guard current == nil, !lastInputUnresolved else { throw error }
            try check()
            return try observeAfter(page)
        }
    }
}

import Foundation

extension TaskExecution {
    /// Labels and exact follow-up queries stay on the local path. A
    /// choice that needs the contents or media type of a result can be
    /// considered by the same thread while the device locates controls.
    func resultView(after step: TaskStep) -> TaskResultView? {
        guard let controller, controller.standalone, controller.entry == .delegated,
              step.kind == .query, step.submit, pending.first?.kind == .query, pending.first?.text == step.text,
              controller.criteria.scopeTitle == nil, controller.composition == nil else { return nil }
        if let next = pending.dropFirst().first {
            if next.kind == .choose {
                return next.first && next.resultKind == .article ? .choice(lease) : .controls
            }
            return next.kind == .query && next.before == step.text ? .controls : nil
        }
        return controller.criteria.kind == .images || controller.criteria.kind == .review ? .choice(lease) : nil
    }

    /// A read has no input to replay. If transport failed before delivery,
    /// use one ordinary observation with the original display as context.
    /// A returned page belongs to the normal foreground and recovery path.
    func choiceControls(after page: TaskPage) throws -> TaskPage {
        do {
            return try refresh(page, for: .decision)
        } catch {
            guard current == nil, !lastInputUnresolved else { throw error }
            try check()
            return try observeAfter(page)
        }
    }
}

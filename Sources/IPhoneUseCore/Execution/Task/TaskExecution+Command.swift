import Foundation

extension TaskExecution {
    /// Explicit operations use the current host observation. A private reading
    /// frame needs a live address, but keyboard input never needs an AX element.
    func executeCommand(_ step: TaskStep, on page: TaskPage) throws -> TaskPage {
        guard let command = step.command else { throw TaskPlan.invalid }
        let source = try page.frame.visual ? full(page) : page
        let result = try send(command.operation.rawValue, command.fields, from: source)
        let released = consumeRelease(on: result)
        if command.operation == .type, let raw = lastFacts["pasteboard"] {
            guard let paste = raw as? TaskReply,
                  let receipt = KeyboardPasteReceipt(paste, source: source.frame.observation) else {
                throw IPhoneUseError("task_clipboard_uncertain", "Inspect clipboard ownership and any pending write")
            }
            if let token = receipt.finishTransaction {
                let finished = try send("text-finish", ["transaction": token], from: result)
                lastInputUnresolved = false
                recordCommand(command, from: source, to: finished)
                return finished
            }
        }
        if released { recordCommand(command, from: source, to: result) }
        return result
    }

    /// Carry dispatch facts across a correction without synthesizing a query
    /// or crediting a result. An adjacent Return belongs to that edit only.
    private func recordCommand(_ command: StandardCommand, from source: TaskPage, to next: TaskPage) {
        guard let controller else { return }
        let prior = controller.literalEdit
        controller.literalEdit = nil
        if command.operation.keyboard { controller.composition = nil }
        if command.operation == .type, let text = command.fields["text"] as? String,
           controller.originalQueries.contains(text) {
            controller.literalEdit = (text, next.frame.observation)
        } else if command.operation == .press, command.fields["key"] as? String == "return",
                  let prior, prior.observation == source.frame.observation {
            if let index = trace.lastIndex(where: { $0["op"] as? String == "press" }) {
                trace[index]["progress"] = "search_submitted"
            }
            controller.issued.insert(prior.query)
            controller.preserveQuery(prior.query, on: next, live: false)
        }
    }

    /// Count the requested step even when resolution produced zero device
    /// requests. The range indexes the original trace, including observations.
    func attempt(_ step: TaskStep, on page: TaskPage, run: () throws -> TaskPage) rethrows -> TaskPage {
        let start = trace.count
        var entry: TaskReply = ["op": step.kind.rawValue, "source": page.frame.observation,
                                "firstTraceIndex": start, "plannerTurn": decisions]
        entry["key"] = step.command?.fields["key"]
        entry["mode"] = step.command?.fields["mode"]
        defer {
            let actions = trace[start...].filter { $0["op"] as? String != "observe" }
            entry["traceCount"] = trace.count - start
            entry["operations"] = actions.compactMap { $0["op"] as? String }
            entry["sent"] = actions.filter { $0["transportStatus"] as? String == "sent" }.count
            attempts.append(entry)
        }
        do {
            return try run()
        } catch {
            entry["obstacle"] = (error as? IPhoneUseError)?.code ?? "task_interrupted"
            throw error
        }
    }
}

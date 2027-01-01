import Foundation

/// A lookup can reach its destination without submitting a search. Keep
/// the resolved choice paired with its source until the very next action.
struct TaskQueryResult {
    let page: TaskPage
    var destination: (step: TaskStep, target: TaskTarget)?
}

extension TaskController {
    /// Only the delegate owns its route. A caller's explicit sequence,
    /// a required search, a refinement and a ranked result keep their order.
    func lookupChoice(for query: TaskStep, pending: [TaskStep]) -> TaskStep? {
        guard entry == .delegated, query.lookupIfMissing, query.before == nil, !criteria.literalInput, !criteria.idle,
              criteria.scopeTitle == nil, criteria.scopeType == nil, criteria.searchLabel == nil,
              originalQueries.count == 1, originalQueries.first == query.text,
              let choice = pending.dropFirst().first, choice.kind == .choose,
              choice.resultKind == .named, !choice.first,
              TaskString.displayTitle(choice.text) == TaskString.displayTitle(query.text) else { return nil }
        return choice
    }
}

extension TaskPage {
    func shortcut(to choice: TaskStep?) -> TaskQueryResult? {
        guard let choice, !frame.elements.contains(where: { $0.isEditor && $0.focused && $0.state != "empty" }),
              let target = visibleDestination(choice) else { return nil }
        return TaskQueryResult(page: self, destination: (choice, target))
    }

    /// A matching keyword by itself can be a previous query. Look for a
    /// named destination, with its own title and any requested qualifiers.
    /// An uncertain match just leaves the original search route in place.
    func visibleDestination(_ choice: TaskStep) -> TaskTarget? {
        func matches(_ label: String, detail: String? = nil) -> Bool {
            guard TaskString.title(label, matches: choice.text, formatted: true) else { return false }
            let caption = TaskString.key(label + " " + (detail ?? ""))
            return choice.terms.allSatisfy { caption.includesQualifier($0) }
        }
        let rows = frame.elements.filter { item in
            guard !item.disabled, !item.directInput, !item.changesState, item.searchCaption == nil,
                  item.representsRow || ["link", "text", "static_text"].contains(item.role),
                  matches(item.label, detail: item.value), outsideCompletions(item.box) else { return false }
            return !sameTitle(item.label, choice.text) || item.role == "link" || item.value?.isEmpty == false ||
                (item.representsRow && !frame.hasKeys && frame.elements.allSatisfy { !$0.isEditor })
        }
        if !rows.isEmpty { return try? nativeTarget(rowTargets(rows, step: choice), step: choice) }
        // Reuse OCR from this observation without waiting for another pass.
        guard let image = availableVision, !image.fastReading else { return nil }
        let lines = image.lines.filter { line in
            line.confidence >= 0.7 && matches(line.text) && visualTitle(line, for: choice) &&
                !sameTitle(line.text, choice.text) && outsideCompletions(line.box)
        }
        return try? visualTarget(lines, step: choice)
    }

    private func outsideCompletions(_ box: CGRect) -> Bool {
        let point = CGPoint(x: box.midX, y: box.midY)
        return frame.inputKeyboard?.grid?.cgRect.contains(point) != true &&
            frame.inputKeyboard?.cells?.contains(where: { $0.rect.cgRect.contains(point) }) != true &&
            !frame.elements.contains { $0.searchCaption != nil && $0.box.contains(point) }
    }
}

private extension String {
    func includesQualifier(_ term: String) -> Bool {
        // A substring inside a longer word can reverse a qualifier's meaning.
        let words = split { !$0.isLetter && !$0.isNumber }
        let qualifier = TaskString.key(term).split { !$0.isLetter && !$0.isNumber }
        guard !qualifier.isEmpty else { return false }
        return words.indices.contains { words[$0...].starts(with: qualifier) }
    }
}

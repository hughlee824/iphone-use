import Foundation

extension TaskElement {
    /// Some native editors expose their prompt as the value until focused.
    /// Text already typed by the user is never a prompt.
    func representsSearch(in bounds: CGRect) -> Bool {
        if isSearch { return true }
        guard isEditor, !focused, state != "nonempty" else { return false }
        let prompt = label.isEmpty ? (value ?? "") : label
        return TaskLine(text: prompt, box: box).searchPrompt(in: bounds, includeHint: true)
    }
}

extension TaskPage {
    /// Prefer an entry for the requested purpose over a generic search icon.
    /// A tie or missing hint leaves the usual AX/visual resolver in charge.
    /// Explicit taps and keyboard commands never go through this ranking.
    func preferredEntry(for step: TaskStep) -> TaskTarget? {
        guard let goal = step.inputGoal else { return nil }
        let opening = goal.purpose == .open || goal.purpose == .separate
        let key = goal.target.map(TaskString.key).flatMap { opening && TaskTarget.isSearch($0) ? nil : $0 }
        guard opening || key != nil || goal.purpose == .refine else { return nil }
        var best = 0
        var matches = [TaskTarget]()
        for item in frame.elements where !item.disabled && frame.bounds.contains(item.center) {
            let area = item.isEditor || (["group", "unknown", "text"].contains(item.role)
                && (item.center.y < frame.bounds.height * 0.25 || item.center.y > frame.bounds.height * 0.75))
            guard area else { continue }
            let prior = goal.purpose == .refine ? step.before : nil
            let rank = item.entryRank(key: key, opening: opening, prior: prior)
            guard rank > 0 else { continue }
            if rank > best { best = rank; matches.removeAll(keepingCapacity: true) }
            if rank == best {
                matches.append(TaskTarget(point: item.center, source: "input_goal", label: item.label))
            }
        }
        if best > 0 { return try? TaskTarget.one(matches) }
        guard let key, let lines = availableVision?.lines else { return nil }
        let found = lines.filter { $0.key == key && $0.searchPrompt(in: frame.bounds, includeHint: true) }
        return try? TaskTarget.one(found.map {
            TaskTarget(point: CGPoint(x: $0.box.midX, y: $0.box.midY), source: "ocr", label: $0.text)
        })
    }

    /// Every search route uses the same live bar. The locator can move focus,
    /// never type into the unexpanded control or pick an adjacent suggestion.
    func focusTarget(_ editor: TaskElement) -> TaskTarget {
        return TaskTarget(point: editor.center, source: "search_focus", label: editor.label)
    }

    func searchTarget(named name: String) throws -> TaskTarget? {
        let generic = TaskTarget.isSearch(name)
        let key = TaskString.key(name)
        if let field = try? searchField(), generic || (!key.isEmpty && (key == TaskString.key(field.label)
            || (field.state != "nonempty" && key == TaskString.key(field.value ?? "")))) {
            return focusTarget(field)
        }
        // Only a fresh image can locate a caption after the page changes.
        // Preserve named scope choices and other ordinary navigation controls.
        guard TaskTarget.namesSearch(name), !frame.hasKeys, searchControls.isEmpty else { return nil }
        if generic { return try? searchEntry() }
        return try? visualSearch(named: name)
    }

    func visualSearch(named name: String? = nil, history: SearchEntryHistory = SearchEntryHistory())
        throws -> TaskTarget? {
        let visible = try vision().lines.filter { line in
            line.searchPrompt(in: frame.bounds, includeHint: true)
                && (name.map { TaskString.contains(line.text, $0) } ?? true)
        }
        let targets = visible.compactMap { line -> TaskTarget? in
            let point = CGPoint(x: line.box.midX, y: line.box.midY)
            return frame.bounds.contains(point) ? TaskTarget(point: point, source: "ocr", label: line.text) : nil
        }
        return try TaskTarget.one(history.ranked(targets, on: frame))
    }
}

private extension TaskElement {
    func entryRank(key: String?, opening: Bool, prior: String?) -> Int {
        if let prior, isEditor, completeValue == prior { return 5 }
        let name = TaskString.key(label)
        let prompt = state == "nonempty" ? "" : TaskString.key(value ?? "")
        if let key, !key.isEmpty, key == name || key == prompt {
            if isEditor { return 4 }
            if TaskTarget.namesSearch(prompt) || TaskTarget.namesSearch(name) { return 3 }
        }
        // A control exposing both a name and a search placeholder is a
        // stronger opening candidate than a bare list search icon.
        if opening, !name.isEmpty, name != prompt, TaskTarget.namesSearch(prompt),
           !TaskTarget.isSearch(prompt), !TaskTarget.namesSearch(name) { return 2 }
        return 0
    }
}

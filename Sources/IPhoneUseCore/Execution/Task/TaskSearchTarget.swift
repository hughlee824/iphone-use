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

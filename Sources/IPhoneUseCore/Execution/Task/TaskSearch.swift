import Foundation

extension TaskPage {
    static let noSearch = IPhoneUseError("task_search_unavailable", "Identify the visible search field or search entry")

    var searchKey: Bool {
        frame.elements.contains { $0.role == "key" && TaskTarget.isSearch($0.label) }
    }

    func searchField() throws -> TaskElement? {
        if let editor = (editingHint ?? confirmedEcho)?.responder, delegated || !frame.partial,
           !frame.elements.contains(where: { $0.focused && $0.ref != editor.ref }) { return editor }
        return try nativeSearch.get()
    }

    func resolveSearchField() throws -> TaskElement? {
        let fields = frame.elements.filter { item in
            guard item.isEditor, !item.disabled, frame.bounds.contains(item.center) else { return false }
            if item.isSearch { return true }
            return item.box.midY < frame.bounds.height * 0.24 && frame.elements.contains {
                $0.role == "button" && TaskTarget.isSearch($0.label) && abs($0.box.midY - item.box.midY) < 12
                    && $0.box.minX >= item.box.maxX
            }
        }
        let active = fields.filter(\.focused)
        if active.count == 1 { return active.first }
        guard fields.count < 2 else { throw TaskTarget.ambiguous }
        return fields.first
    }

    func searchEntry() throws -> TaskTarget? {
        let entries = frame.elements.filter {
            !$0.isEditor && !$0.disabled && ["button", "unknown", "tab", "link"].contains($0.role)
                && TaskTarget.isSearch($0.label) && clear($0.center, except: $0.ref)
        }
        let targets = entries.map { TaskTarget(point: $0.center, source: "ax", label: $0.label) }
        if let hit = try TaskTarget.one(targets) { return hit }
        guard !frame.hasKeys else { return nil }
        if let hit = try iconEntry() { return hit }
        let visible = try vision().lines.filter { line in
            line.confidence >= 0.77 && TaskTarget.isSearch(line.text)
                && (line.box.midY < frame.bounds.height * 0.20 || line.box.midY > frame.bounds.height * 0.78)
        }
        return try TaskTarget.one(visible.compactMap {
            let point = CGPoint(x: $0.box.midX, y: $0.box.midY)
            return clear(point) ? TaskTarget(point: point, source: "ocr", label: $0.text) : nil
        })
    }

    /// Exact, already-visible suggestions only. A matching string in the search
    /// editor, keyboard, arbitrary result or message history is not a suggestion.
    func suggestion(_ step: TaskStep) throws -> TaskTarget? {
        if let hint = frame.searchHint, hint.suggestions != nil {
            return try visibleSuggestion(step, hint: hint)
        }
        guard step.submit, searchKey, !TaskTarget.sensitive(step.text),
              try searchField() != nil || frame.searchHint != nil,
              !frame.elements.contains(where: { $0.focused && !$0.isSearch && $0.box.midY > frame.bounds.height * 0.3 })
        else { return nil }
        let top = max(0.13 * frame.bounds.height, try searchField()?.box.maxY ?? 0)
        let bottom = frame.elements.filter { $0.role == "key" }.map(\.box.minY).min() ?? frame.bounds.midY
        func eligible(_ line: TaskLine) -> Bool {
            line.box.midY > top && line.box.maxY < bottom && line.confidence >= 0.7
                && TaskString.key(line.text) == TaskString.key(step.text)
        }
        let native = labels.filter(eligible)
        let matches = native.isEmpty ? try vision().lines.filter(eligible) : native
        return try TaskTarget.one(matches.compactMap { item in
            let center = CGPoint(x: item.box.midX, y: item.box.midY)
            return clear(center) ? TaskTarget(point: center, source: native.isEmpty ? "ocr" : "ax",
                                              label: item.text) : nil
        })
    }
}

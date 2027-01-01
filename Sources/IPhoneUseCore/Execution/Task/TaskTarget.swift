import Foundation

/// Resolve labels to *this* page only. Equivalent AX paths at one point represent
/// one location. Different rows with the same name require a decision by the caller.
struct TaskTarget {
    let point: CGPoint
    let source: String
    let label: String

    static let ambiguous = IPhoneUseError("task_ambiguous", "Several distinct visible targets match")
    static let missing = IPhoneUseError("task_target_missing", "No matching navigation target on this screen")

    static func one(_ choices: [Self], first: Bool = false) throws -> Self? {
        guard let target = choices.first else { return nil }
        guard first || choices.allSatisfy({ abs(target.point.x - $0.point.x) <= 4
            && abs(target.point.y - $0.point.y) <= 4 }) else { throw ambiguous }
        return target
    }

    static let searchVerbs = ["search", "find", "搜索", "搜尋", "查找", "rechercher", "buscar", "suchen", "検索"]

    static func isSearch(_ value: String) -> Bool {
        searchVerbs.contains(TaskString.key(value))
    }

}

extension TaskElement {
    var directInput: Bool {
        isEditor || ["switch", "slider", "stepper", "toggle", "checkbox", "radio_button", "key",
                     "secure_text_field", "password_field"].contains(role)
    }

    var changesState: Bool {
        if directInput && !isEditor { return true }
        if ["0", "1", "on", "off", "true", "false"].contains(TaskString.key(value ?? "")) { return true }
        return false
    }

    var isSearch: Bool {
        role == "search_field"
            || (isEditor && (TaskTarget.isSearch(label) || identifier.lowercased().contains("search")))
    }
}

extension TaskPage {
    func target(_ step: TaskStep, allowVision: Bool = true, resultsOnly: Bool = false) throws -> TaskTarget? {
        if step.kind == .choose, step.resultKind != .named { return try rankedResult(step) }
        let choose = step.kind == .choose
        // A keyboard completion and a document can have exactly the same
        // title. Match the row's purpose before ranking labels. Nested AX
        // text and OCR aliases of the same completion are the same row.
        let suggestions = resultsOnly && choose ? frame.elements.compactMap {
            $0.searchCaption == nil ? nil : $0.box
        } : []
        func resultRow(_ box: CGRect) -> Bool {
            !suggestions.contains { $0.contains(CGPoint(x: box.midX, y: box.midY)) }
        }
        let caption = continuous && choose ? TaskString.caption(step.text) : ""
        let matches: (String) -> Bool = { label in
            if choose {
                return (TaskString.contains(label, step.text) ||
                    (caption.count >= 3 && TaskString.caption(label).contains(caption)))
                    && (self.delegated || step.terms.allSatisfy { TaskString.contains(label, $0) })
            }
            return self.sameTitle(label, step.text)
        }
        let items = frame.elements.filter { item in
            guard resultRow(item.box), !choose || (!item.isEditor && item.role != "key") else { return false }
            if item.representsRow, !choose {
                return TaskString.title(item.label, matches: step.text, formatted: self.continuous)
            }
            return matches(item.label)
        }
        let ordered = rowTargets(items, step: step).sorted {
            ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX)
        }
        let ranked = preferredResults(ordered, step: step, label: \.label, box: \.box)
        let primary = ranked.filter { $0.role != "text" || choose || step.kind == .find }
        if let hit = try nativeTarget(primary, step: step) { return hit }
        if primary.count != ranked.count, let hit = try nativeTarget(ranked, step: step) { return hit }
        if !allowVision { return nil }
        if step.kind == .find { return try visualFind(step, image: vision()) }
        let image = try vision()
        let exact = image.lines.filter {
            matches($0.text) && visualTitle($0, for: step) && resultRow($0.box)
        }
        if let hit = try visualTarget(exact, step: step) { return hit }
        if delegated, resultsOnly, choose, !image.fastReading,
           let line = alternateCaption(step.text, in: image.lines),
           visualTitle(line, for: step), resultRow(line.box) {
            return try? visualTarget([line], step: step)
        }
        return nil
    }

    func visualFind(_ step: TaskStep, image: TaskVision) throws -> TaskTarget? {
        guard step.kind == .find, !image.fastReading else { return nil }
        return try visualTarget(image.lines.filter { sameTitle($0.text, step.text) }, step: step)
    }

    func nativeTarget(_ items: [TaskElement], step: TaskStep) throws -> TaskTarget? {
        var choices: [TaskTarget] = []
        for item in items where frame.bounds.contains(item.center) {
            let box = item.box
            // Aim at the title side of wide result rows, away from trailing accessory actions.
            let titleX = box.width > frame.bounds.width * 0.6 ? box.minX + box.width * 0.32 : box.midX
            let title = try resultTitle(item, for: step)
            let point = title ?? CGPoint(x: titleX, y: box.midY)
            let source = title == nil ? "ax" : "ax_ocr"
            choices.append(TaskTarget(point: point, source: source, label: item.label))
            // A find only reports presence. For an explicit first match
            // the remaining rows cannot change the chosen destination.
            if step.kind == .find || step.first { return choices.first }
        }
        return try TaskTarget.one(choices, first: step.first)
    }

    func visualTarget(_ items: [TaskLine], step: TaskStep) throws -> TaskTarget? {
        let eligible = items.filter { line in
            ((continuous && step.kind != .find) || line.confidence >= 0.65) && frame.bounds.contains(line.box) &&
                line.box.midY > frame.bounds.height * 0.05
        }.sorted { ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX) }
        var hits: [TaskTarget] = []
        for item in preferredResults(eligible, step: step, label: \.text, box: \.box) {
            let point = CGPoint(x: item.box.midX, y: item.box.midY)
            hits.append(TaskTarget(point: point, source: "ocr", label: item.text))
            if step.kind == .find || step.first { return hits.first }
        }
        return try TaskTarget.one(hits, first: step.first)
    }

    func isNavigation(at point: CGPoint) -> Bool {
        frame.elements.contains { item in
            item.box.contains(point) && ["cell", "table_row", "link", "tab"].contains(item.role)
        }
    }
}

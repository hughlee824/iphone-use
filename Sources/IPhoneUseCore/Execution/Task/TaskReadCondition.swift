import Foundation

/// Decide whether to pause for review. Never infer task success from a match.
/// A clipped row can reappear on the next screen. Group it by title, not its
/// changing y position or the number of AX aliases on a single page.
struct TaskReadCondition {
    private let minimum: Int
    private let headings: [String]
    private(set) var header: TaskLine?
    private var missing: Set<String>
    private var titles = Set<String>()
    private var lastRows: (observation: String, matched: Bool)?

    init(_ step: TaskStep) {
        minimum = step.minimum
        headings = step.section ? step.terms : []
        missing = Set(step.terms)
    }

    var ready: Bool { minimum == 1 ? missing.isEmpty : titles.count >= minimum }

    mutating func match(_ lines: [TaskLine], identities: [TaskReadIdentity], delegated: Bool = false) {
        missing.subtract(identities.map { $0.term })
        missing = missing.filter { term in
            !lines.contains {
                TaskString.contains($0.text, term) || (delegated && Self.heading($0.text, matches: term))
            }
        }
    }

    /// OCR can include a disclosure glyph in a heading. This only suggests
    /// where to pause for a review. It cannot locate or activate a control.
    static func heading(_ text: String, matches name: String) -> Bool {
        let title = text.prefix { !",，:：\n".contains($0) }
        return TaskString.displayTitle(String(title)) == TaskString.displayTitle(name)
    }

    /// Look for wrapping prose at the scale of the page. Captions in
    /// adjacent cards, toolbar labels and widely spaced list entries are
    /// poor hints. This uses the current OCR result, never another scan.
    static func passage(_ image: TaskVision, width: CGFloat) -> CGRect? {
        let rows = (image.lines + image.headingHints).filter { line in
            let box = line.box
            return box.minY > image.height * 0.1 && box.maxY < image.height * 0.92 &&
                box.height > 0 && box.width > width * 0.36 && line.text.filter(\.isLetter).count >= 8
        }.sorted { $0.box.minY < $1.box.minY }
        for (lead, next) in zip(rows, rows.dropFirst()) {
            let first = lead.box
            let second = next.box
            let scale = max(first.height, second.height)
            let stride = second.midY - first.midY
            guard max(lead.confidence, next.confidence) >= 0.5,
                  first.width > 0.66 * width, min(first.height, second.height) >= 0.6 * scale,
                  stride >= scale * 0.8, stride <= scale * 2.15 else { continue }
            let aligned = min(abs(first.minX - second.minX), abs(first.maxX - second.maxX))
            if aligned < scale * 1.2 { return first.union(second) }
        }
        return nil
    }

    mutating func scan(_ page: TaskPage, image: TaskVision, identities: [TaskReadIdentity] = [],
                       delegated: Bool = false) {
        if !headings.isEmpty {
            let possible = image.lines + (delegated ? image.headingHints : []) + page.labels
            header = possible.first { row in
                guard row.box.midY > image.height * 0.1, row.box.midY < image.height * 0.96 else { return false }
                if delegated { return headings.contains { Self.heading(row.text, matches: $0) } }
                return row.confidence >= 0.5 && headings.contains { TaskReadingEvidence.label(row.text, matches: $0) }
            }
            if header != nil { missing.removeAll() }
            return
        }
        if minimum == 1 {
            match(page.labels + image.lines, identities: identities, delegated: delegated)
            return
        }
        guard let word = missing.first else { return }
        // Do not count AX and OCR renderings of a row as two sightings.
        let top = image.height * 0.12
        let bottom = image.height * 0.93
        if recordRows(on: page) { return }
        let visible = image.lines.filter {
            $0.confidence >= 0.5 && $0.box.midY > top && $0.box.midY < bottom && TaskString.contains($0.text, word)
        }
        record(visible.map(\.text), word: word)
    }

    @discardableResult
    mutating func recordRows(on page: TaskPage) -> Bool {
        guard minimum > 1, let word = missing.first else { return false }
        if let lastRows, lastRows.observation == page.frame.observation { return lastRows.matched }
        let height = page.frame.bounds.height
        let rows = page.frame.elements.filter {
            $0.representsRow && $0.box.midY > height * 0.12 && $0.box.midY < height * 0.93 &&
                TaskString.contains($0.label, word)
        }
        record(rows.map(\.label), word: word)
        lastRows = (page.frame.observation, !rows.isEmpty)
        return !rows.isEmpty
    }

    /// A planner may use the list title as the repeated word. Present the
    /// first entries for review instead of looking for that title in every row.
    func hasListPreview(on page: TaskPage) -> Bool {
        guard minimum > 1, titles.isEmpty, let term = missing.first else { return false }
        let bounds = page.frame.bounds
        let heading = page.frame.elements.first { item in
            ["text", "static_text", "heading"].contains(item.role) &&
                item.box.midY < bounds.height * 0.23 && item.box.midY > 24 &&
                TaskString.key(item.label).hasPrefix(TaskString.key(term))
        }
        guard let heading else { return false }
        let rows = page.frame.elements.filter {
            ["cell", "row", "list_item", "table_row"].contains($0.role) &&
                $0.box.minY >= heading.box.maxY && bounds.contains($0.box) && !$0.label.isEmpty
        }
        return Set(rows.map { $0.box.minY }).count >= minimum
    }

    private mutating func record(_ labels: [String], word: String) {
        for label in labels {
            let key = TaskString.key(String(label.prefix { !",，•\n".contains($0) }))
            if TaskString.contains(key, word) { titles.insert(key) }
        }
    }
}

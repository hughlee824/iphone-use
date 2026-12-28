import Foundation

extension TaskString {
    static func hasEntryArrow(_ label: String) -> Bool {
        guard let last = label.last else { return false }
        return label.count > 1 && ">›»❯〉→".contains(last)
    }

    /// Normalize display typography only. Keep typed text, identifiers and
    /// the exact wording of a reviewed stateful action unchanged.
    static func displayTitle(_ label: String) -> String {
        let folded = key(label)
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
        guard hasEntryArrow(folded) else { return folded }
        return folded.dropLast().trimmingCharacters(in: .whitespaces)
    }

    // Some native list items speak their title followed by a subtitle or value.
    // A prefix within a word is never a title match.
    static func title(_ label: String, matches requested: String, formatted: Bool = false) -> Bool {
        let full = formatted ? displayTitle(label) : key(label)
        let wanted = formatted ? displayTitle(requested) : key(requested)
        guard !wanted.isEmpty else { return false }
        if full == wanted { return true }
        guard full.hasPrefix(wanted) else { return false }
        let remainder = full.dropFirst(wanted.count).drop(while: \.isWhitespace)
        return remainder.first.map { ",，•".contains($0) } == true
    }
}

extension TaskElement {
    var representsRow: Bool {
        ["cell", "row", "list_item", "table_row", "group", "unknown"].contains(role)
    }

    func header(in screen: CGRect) -> Bool {
        guard ["text", "static_text", "heading", "unknown"].contains(role) else { return false }
        return box.midY < screen.height * 0.14 && abs(box.midX - screen.midX) < screen.width * 0.12
            && box.width < screen.width * 0.82
    }
}

extension TaskPage {
    func sameTitle(_ text: String, _ requested: String) -> Bool {
        if delegated { return TaskString.displayTitle(text) == TaskString.displayTitle(requested) }
        return TaskString.key(text) == TaskString.key(requested)
    }

    /// The model may describe one card with its title and separate byline.
    /// Extra words rank equal titles. They never veto the only title or
    /// request another recognition pass. Local callers retain literal terms.
    func preferredResults<Item>(_ items: [Item], step: TaskStep, label: KeyPath<Item, String>,
                                box: KeyPath<Item, CGRect>, hint: CGPoint? = nil) -> [Item] {
        guard delegated, step.kind == .choose, items.count > 1 else { return items }
        if let hint {
            let selected = items.filter { $0[keyPath: box].contains(hint) }
            if !selected.isEmpty { return selected }
            let nearby = items.filter { $0[keyPath: box].insetBy(dx: -15, dy: -16).contains(hint) }
            if nearby.count == 1 { return nearby }
        }
        guard !step.terms.isEmpty else { return items }
        let lines = labels + (availableVision?.lines ?? [])
        var scores = [Int](repeating: 0, count: items.count)
        for term in step.terms {
            let nearby = lines.filter { TaskString.contains($0.text, term) }
            for (index, item) in items.enumerated() {
                let title = item[keyPath: box]
                if TaskString.contains(item[keyPath: label], term) {
                    scores[index] += 2
                } else if nearby.contains(where: { line in
                    // Prefer text in this column. A subheading can have a
                    // different parent or be a separate line of pixels.
                    let distance = max(line.box.minY - title.maxY, title.minY - line.box.maxY)
                    return title.maxX > line.box.minX && line.box.maxX > title.minX &&
                        distance < max(20, line.box.height * 1.5)
                }) {
                    scores[index] += 1
                }
            }
        }
        let best = scores.max()
        return items.indices.compactMap { scores[$0] == best ? items[$0] : nil }
    }

    func showsTitle(_ requested: String) -> Bool {
        frame.elements.contains { element in
            !element.disabled && element.header(in: frame.bounds)
                && sameTitle(element.label, requested)
        }
    }

    /// Collapse nested projections of the same row, never two list rows which
    /// merely happen to have identical text. Prefer the title over the whole cell.
    func rowTargets(_ candidates: [TaskElement], step: TaskStep) -> [TaskElement] {
        let items = candidates.filter { item in
            if step.kind != .find && item.header(in: frame.bounds) { return false }
            return !item.disabled && frame.bounds.contains(item.center)
        }
        if step.kind != .choose { return items }
        let exact = items.filter { TaskString.title($0.label, matches: step.text) }
        let choices = exact.isEmpty || step.first ? items : exact
        return choices.filter { item in
            guard item.representsRow else { return true }
            return !choices.contains { nested in
                guard item.ref != nested.ref, item.box.contains(nested.center),
                      nested.box.height <= item.box.height, !nested.changesState else { return false }
                if nested.parent == item.ref { return nested.box.width < item.box.width || !nested.representsRow }
                // AX can project the same title as a sibling of its cell.
                // Keep distinct rows, including duplicate labels in different columns.
                return delegated && !nested.representsRow && !nested.directInput && !item.changesState &&
                    item.box.contains(nested.box) && TaskString.caption(nested.label) == TaskString.caption(item.label)
            }
        }
    }

    func resultTitle(_ item: TaskElement, for step: TaskStep) throws -> CGPoint? {
        guard step.kind == .choose, item.representsRow, item.box.height > 64,
              result["screenshot"] != nil else { return nil }
        let lines = try delegated ? availableVision?.lines ?? [] : vision(wait: 0.5).lines
        let choices = lines.filter { line in
            guard line.confidence >= 0.67, frame.bounds.contains(line.box),
                  item.box.insetBy(dx: -3, dy: -3).contains(line.box) else { return false }
            return TaskString.contains(line.text, step.text)
        }
        guard choices.count == 1, let row = choices.first else { return nil }
        let point = CGPoint(x: row.box.midX, y: row.box.midY)
        guard clear(point, except: item.ref), navigableTitle(row.text) else {
            throw TaskTarget.unsafe
        }
        return point
    }

    func sponsored(_ box: CGRect) -> Bool {
        let indicators = ["sponsored", "ad", "advertisement", "promoted", "广告", "廣告"]
        return frame.elements.contains {
            box.contains($0.center) && indicators.contains(TaskString.key($0.label))
        }
    }

    func visualTitle(_ line: TaskLine, for step: TaskStep) -> Bool {
        guard step.kind == .choose else { return true }
        let height = frame.bounds.height
        return line.box.minY > height * 0.10 && line.box.maxY < height * 0.94
            && !frame.elements.contains { $0.isEditor && $0.box.intersects(line.box) }
    }
}

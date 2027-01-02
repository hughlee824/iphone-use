import Foundation

/// A locator looks for *content*, not a copy of the query in the input
/// strip. These hints describe evidence, never the outcome of a command.
struct TaskPassage {
    var hit: TaskLine?
    var hasContext = false
    var headings: [String] = []
    var entry: TaskTarget?

    init(_ page: TaskPage, image: TaskVision?, terms: [String],
         bar: TaskDocumentControls.Bar? = nil, outline: Bool = false) {
        let screen = page.frame.bounds
        let rows = Self.body(on: page, image: image, strip: bar?.strip)
        for term in terms {
            let matches = rows.filter { TaskString.contains($0.text, term) }
            if let strong = matches.first(where: { Self.prose(around: $0, in: rows, width: screen.width) }) {
                hit = strong
                hasContext = true
                break
            }
            if hit == nil { hit = matches.first ?? Self.wrapped(term, in: rows) }
        }
        if let hit, !hasContext { hasContext = Self.prose(around: hit, in: rows, width: screen.width) }
        // The fast and multilingual readers can disagree on letter shapes.
        // A second view of the same pixels can recover a *passage*, never a
        // button, outline link or input value. The page owns both OCR jobs.
        if hit == nil, image?.fastReading == false, terms.contains(where: TaskString.latin),
           let alternative = page.quickCaptions(wait: 0.30) {
            let extra = Self.body(on: page, image: alternative, strip: bar?.strip)
            for term in terms where TaskString.latin(term) {
                if let line = extra.first(where: { TaskString.contains($0.text, term) })
                    ?? Self.wrapped(term, in: extra) {
                    hit = line
                    hasContext = Self.prose(around: line, in: extra, width: screen.width)
                    break
                }
            }
        }
        recordHeadings(page, rows: rows, terms: terms, bar: bar, outline: outline)
    }

    private mutating func recordHeadings(_ page: TaskPage, rows: [TaskLine], terms: [String],
                                         bar: TaskDocumentControls.Bar?, outline: Bool) {
        guard bar == nil else { return }
        let suggestions = rows.filter { line in
            line.text.count < 96 && (Self.disclosure(line.text) || page.frame.elements.contains {
                $0.disclosure != nil && $0.box.contains(CGPoint(x: line.box.midX, y: line.box.midY))
            })
        }
        let titles = outline ? rows.filter { $0.text.count < 96 } : suggestions
        var seen = Set<String>()
        headings = titles.compactMap { line in
            let title = Self.title(line.text)
            return !title.isEmpty && seen.insert(title).inserted ? line.text : nil
        }
        let targets = titles.compactMap { line -> TaskTarget? in
            guard terms.contains(where: { TaskString.displayTitle($0) == Self.title(line.text) }) else { return nil }
            let point = CGPoint(x: line.box.midX, y: line.box.midY)
            return TaskTarget(point: point, source: "document_heading", label: line.text)
        }
        entry = try? TaskTarget.one(targets)
    }

    var offersNavigation: Bool { headings.count >= 2 }

    private static func body(on page: TaskPage, image: TaskVision?, strip: CGRect?) -> [TaskLine] {
        let height = page.frame.bounds.height
        let labels = page.labels + (image?.lines ?? [])
        let editors = page.frame.elements.filter { $0.isEditor || $0.directInput }
        return labels.filter { line in
            guard line.box.midY > height * 0.05, line.box.midY < height * 0.93, line.confidence >= 0.5,
                  strip?.intersects(line.box) != true else { return false }
            return !editors.contains { $0.box.contains(CGPoint(x: line.box.midX, y: line.box.midY)) }
        }.sorted { $0.box.midY < $1.box.midY }
    }

    private static func wrapped(_ term: String, in lines: [TaskLine]) -> TaskLine? {
        for (first, second) in zip(lines, lines.dropFirst()) {
            let gap = second.box.midY - first.box.midY
            guard gap >= first.box.height * 0.5, gap <= first.box.height * 2.5,
                  TaskString.contains(first.text + " " + second.text, term) ||
                  TaskString.contains(first.text + second.text, term) else { continue }
            return TaskLine(text: first.text + " " + second.text, box: first.box.union(second.box))
        }
        return nil
    }

    private static func prose(around hit: TaskLine, in rows: [TaskLine], width: CGFloat) -> Bool {
        if hit.text.count >= 100 { return true }
        var previous = hit
        var length = hit.text.count
        for line in rows where line.box.midY > previous.box.midY + previous.box.height * 0.45 {
            guard line.box.minY - previous.box.maxY <= max(24, previous.box.height * 1.8) else { break }
            guard line.box.width >= width * 0.48, !disclosure(line.text) else { continue }
            previous = line
            length += line.text.count
            if length >= 90 || previous.box.midY - hit.box.midY >= hit.box.height * 3 { return true }
        }
        return false
    }

    private static let arrows = CharacterSet(charactersIn: "⌄⌃∨∧›»❯〉→▸▾▶▼►~﹀v^>˅ᐯ")
    private static func disclosure(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first else { return false }
        if first == "v" { return text.hasPrefix("v ") }
        return arrows.contains(first) || TaskString.hasEntryArrow(text)
    }

    private static func title(_ text: String) -> String {
        var title = TaskString.displayTitle(text)
        if disclosure(text), let first = text.unicodeScalars.first, arrows.contains(first) {
            title = String(title.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        return title
    }
}

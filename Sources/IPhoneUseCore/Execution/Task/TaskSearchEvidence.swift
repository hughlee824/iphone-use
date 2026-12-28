import Foundation

/// Describe what is visible separately from the record of sent keystrokes.
/// These hints never decide an answer or grant permission for another input.
struct TaskSearchEvidence {
    enum Hint: String {
        case loading, newStatus, newTextContainingQuery, noResponseDetected, priorTextOnly
    }

    let query: String
    let live: Bool
    private var original: Set<String>
    private var latest: (observation: String, hint: Hint)?

    init(_ query: String, live: Bool, original: TaskPage) {
        self.query = query
        self.live = live
        self.original = Self.signals(on: original, query: query)
    }

    mutating func include(_ page: TaskPage) {
        original.formUnion(Self.signals(on: page, query: query))
        latest = nil
    }

    private static func signals(on page: TaskPage, query: String) -> Set<String> {
        let key = TaskString.key(query)
        let field = try? page.searchField()
        let candidates = page.frame.inputKeyboard?.cells ?? []
        return Set(page.labels.compactMap { line -> String? in
            guard page.frame.bounds.intersects(line.box),
                  !candidates.contains(where: { $0.rect.cgRect.intersects(line.box) }) else { return nil }
            if let field {
                let above = field.box.midY > page.frame.bounds.midY
                if above ? line.box.maxY >= field.box.minY : line.box.minY <= field.box.maxY { return nil }
            }
            if let marker = TaskLiveResults.resultMarker(line.text) { return marker }
            let label = line.key
            return label != key && label.contains(key) ? label : nil
        })
    }

    mutating func signal(on page: TaskPage) -> Hint {
        if let latest, latest.observation == page.frame.observation { return latest.hint }
        let hint = read(on: page)
        latest = (page.frame.observation, hint)
        return hint
    }

    private func read(on page: TaskPage) -> Hint {
        if page.frame.elements.contains(where: { ["progress_indicator", "activity_indicator"].contains($0.role) }) {
            return .loading
        }
        let signals = Self.signals(on: page, query: query)
        let added = signals.subtracting(original)
        if added.contains(where: { TaskLiveResults.resultMarker($0) != nil }) { return .newStatus }
        if !added.isEmpty { return .newTextContainingQuery }
        return signals.isEmpty ? .noResponseDetected : .priorTextOnly
    }

    mutating func context(on page: TaskPage) -> TaskReply? {
        guard let field = try? page.searchField(), field.value == query else { return nil }
        return ["query": query, "observation": page.frame.observation, "live": live, "hint": signal(on: page).rawValue]
    }
}

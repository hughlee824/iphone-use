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

extension TaskExecution {
    func describeSearch(on page: TaskPage?, context: inout TaskReply) {
        guard controller?.entry == .delegated, let submitted else { return }
        let relevant = searchEvidence?.query == submitted
        if !relevant || searchEvidence?.live != true { context["submitted"] = submitted }
        if relevant, let page { context["searchEvidence"] = searchEvidence?.context(on: page) }
    }

    func searchLanding(_ step: TaskStep, from start: TaskPage, on page: TaskPage,
                       controller: TaskController) throws -> TaskPage {
        let live = trace.last?["progress"] as? String == "live_search_result" || !step.submit
        if live, searchEvidence?.query == step.text, searchEvidence?.live == true {
            searchEvidence?.include(start)
        } else {
            searchEvidence = TaskSearchEvidence(step.text, live: live, original: start)
        }
        // Only an immediate final edit can benefit from a single later view.
        // Reuse any existing readback, explicit response or planned next step.
        guard !step.submit, controller.standalone, pending.count == 1, !lastInputUnresolved, !atActionLimit,
              justEdited,
              lastFacts["afterObservationID"] as? String == page.frame.observation,
              (try? page.searchField())?.value == step.text else { return page }
        switch searchEvidence?.signal(on: page) {
        case .loading, .noResponseDetected, .priorTextOnly: return try refresh(page, for: .searchResult)
        default: return page
        }
    }

    private var justEdited: Bool {
        if trace.last?["selection"] as? String == "ime_candidate" {
            return lastFacts["contactReleaseQueued"] as? Bool == true
        }
        return trace.last?["op"] as? String == "type" && lastFacts["keyboardReleaseQueued"] as? Bool == true
    }
}

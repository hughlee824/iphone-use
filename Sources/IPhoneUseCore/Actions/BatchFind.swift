import Foundation

/// A find supplies a condition, not an instruction to swipe a fixed number of
/// times. Only this local search needs to decide where to scroll and when to
/// report that the visible list has run out of new information.
struct BatchFind {
    private let container: String
    private let label: String
    private var identity: String?
    private var observation: String?
    private var previous: [String] = []
    private var found = false

    init(container: String, label: String) {
        self.container = container
        self.label = label
    }

    mutating func next(in frame: BatchFrame) throws -> [String: Any]? {
        guard !found, observation != frame.observation else {
            throw IPhoneUseError("batch_find_stopped", "No new observation for this search")
        }
        let list = frame.elements.first { element in
            if observation == nil { return element.ref == container }
            return identity != nil && element.identity == identity
        }
        guard let list, let rect = list.rect?.cgRect.intersection(frame.screen.cgRect), !rect.isEmpty else {
            throw IPhoneUseError("batch_find_stopped", "No current address for the requested container")
        }

        var inside = Set([list.ref])
        var contents: [String] = []
        for item in frame.elements where item.parent.map(inside.contains) == true {
            inside.insert(item.ref)
            guard let row = item.rect?.cgRect, rect.intersects(row), !item.label.isEmpty else { continue }
            if item.label == label {
                found = true
                return nil
            }
            contents.append("\(item.label)@\(row.midY)")
        }
        if observation != nil, contents == previous {
            throw IPhoneUseError("batch_find_stopped", "No new visible rows. Inspect the latest observation.")
        }
        observation = frame.observation
        previous = contents
        identity = list.identity
        return [
            "reference": frame.observation,
            "fromX": Double(rect.midX), "fromY": Double(rect.maxY - rect.height * 0.2),
            "toX": Double(rect.midX), "toY": Double(rect.minY + rect.height * 0.2),
            "velocity": 1500.0, "holdDuration": 0.10
        ]
    }
}

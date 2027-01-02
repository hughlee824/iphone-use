import Foundation

/// Per task, keep the *meaning* of a route, not its live coordinates or AX
/// identities. The planner can distinguish a familiar list from a new detail.
struct TaskNavigationMemory {
    struct Destination {
        let observation: String
        let title: String
        let detail: String
        let bundle: String?
        let display: String

        var context: TaskReply { ["observation": observation, "title": title, "detail": detail] }
    }

    private(set) var origin: Destination?
    private var visits = [TaskReply]()
    var enteredObject = false
    var menuPage: String?
    var filterClosed = false

    var context: TaskReply? {
        guard origin != nil || !visits.isEmpty else { return nil }
        var result: TaskReply = ["visits": visits]
        result["beforeSearch"] = origin?.context
        return result
    }

    mutating func see(_ page: TaskPage, lookingFor title: String) {
        guard origin == nil, page.delegated, !page.frame.hasKeys,
              let item = page.stateDestination(title) else { return }
        let frame = page.frame
        origin = Destination(observation: frame.observation, title: title, detail: item.detail,
                             bundle: frame.bundle, display: frame.display)
    }

    mutating func visit(_ target: TaskTarget, from page: TaskPage, to next: TaskPage) {
        var visit: TaskReply = ["from": page.frame.observation, "to": next.frame.observation,
                                "via": target.source, "label": String(target.label.prefix(160))]
        let headings = next.frame.elements.filter { $0.header(in: next.frame.bounds) && !$0.label.isEmpty }
        if let heading = headings.first { visit["heading"] = String(heading.label.prefix(120)) }
        let choices = next.searchControls.map(\.label).prefix(4)
        if !choices.isEmpty { visit["searchOptions"] = Array(choices) }
        visits.append(visit)
        if visits.count > 8 { visits.removeFirst() }
    }
}

extension TaskFrame {
    // Only the title aligned with an exposed navigation bar is relevant.
    // A recycled cell, a background window or a foreign subtree cannot name it.
    static func titles(_ nodes: [AXNode], layout: AXListContext, frame: TaskFrame) -> [String]? {
        let screen = frame.bounds
        let controls = frame.elements.filter {
            $0.box.midY < screen.height * 0.16 && $0.box.width < screen.width * 0.32 &&
                abs($0.box.midX - screen.midX) > screen.width * 0.26 && !$0.isEditor
        }
        guard !controls.isEmpty else { return nil }
        var candidates = Set<String>()
        for node in nodes {
            guard node.label.count <= 160, let box = NativeTextResponder.rect(node),
                  box.midY > 20, box.midY < screen.height * 0.16, box.height < screen.height * 0.115,
                  box.width < screen.width * 0.8, abs(box.midX - screen.midX) < screen.width * 0.18,
                  layout.bounds[node.index].contains(box), controls.contains(where: {
                      abs($0.box.midY - box.midY) < 12 && !$0.box.intersects(box)
                  }) else { continue }
            candidates.insert(node.label)
        }
        return candidates.count == 1 ? Array(candidates) : nil
    }
}

import Foundation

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

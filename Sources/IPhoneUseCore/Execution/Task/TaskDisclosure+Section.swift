import Foundation
import IPhoneUseRunnerSupport

extension TaskDisclosure {
    /// Keep only a structural link from a visible row to the nearest
    /// section label at the top edge of its own list. This label supplies
    /// neither an input reference nor evidence that the title was visible.
    static func clippedSection(for row: AXNode, in nodes: [AXNode], screen: CGRect) -> String? {
        guard let rect = NativeTextResponder.rect(row), rect.minY < screen.midY,
              let pid = row.processIDUnlessExternal else { return nil }
        var item = row
        for _ in 0..<8 {
            guard let parent = item.parent, nodes.indices.contains(parent), parent < item.index else { return nil }
            let container = nodes[parent]
            if ["collection_view", "table", "list", "table_view"].contains(container.role) {
                return precedingTitle(in: nodes, before: item, screen: screen, pid: pid)
            }
            item = container
        }
        return nil
    }

    private static func precedingTitle(in nodes: [AXNode], before item: AXNode,
                                       screen: CGRect, pid: Int) -> String? {
        guard nodes.indices.contains(item.index), let row = NativeTextResponder.rect(item) else { return nil }
        let heading = nodes[..<item.index].reversed().first { node in
            node.parent == item.parent && !node.label.isEmpty &&
                !["cell", "table_row", "scroll_bar"].contains(node.role)
        }
        guard let title = heading, title.label.count <= 120, title.processIDUnlessExternal == pid,
              ["heading", "text", "static_text", "unknown"].contains(title.role),
              title.attributes["visible"] as? Bool != false, title.attributes["hidden"] as? Bool != true,
              title.attributes["candidateVisibilityUnknown"] as? Bool != true,
              let box = NativeTextResponder.rect(title), screen.intersects(box),
              box.midY < screen.minY + 0.12 * screen.height, box.maxY <= row.minY + 2,
              box.width > screen.width * 0.5, abs(box.midX - row.midX) < screen.width * 0.1 else { return nil }
        return title.label
    }
}

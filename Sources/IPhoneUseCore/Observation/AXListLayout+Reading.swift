import Foundation

extension AXListLayout {
    // Some documents put the title and passage on a container. Its children
    // only draw the text. Keep the container's own words, never a summary of
    // other fields in a clipped row. This projection supplies no input targets.
    mutating func retainReadingText(_ nodes: [AXNode], context: AXListContext) {
        var candidates = [Int]()
        for node in nodes {
            let index = node.index
            guard !selected.contains(index) || incompleteContent.contains(index),
                  ["group", "unknown", "text"].contains(node.role),
                  node.value is String || node.label.contains(where: \.isNewline),
                  context.row[index] != index, !context.hidden[index], !context.unlocatedRow[index],
                  context.controlOwner[index] == nil, !(node.attributes["keyboardFocus"] is Bool),
                  AXPresentationTraits(node).isDisjoint(with: [.adjustable, .secureTextField]),
                  let frame = PresentedAX.rect(node.attributes["frame"]) else { continue }
            let exposed = context.bounds[index].intersection(frame)
            guard !exposed.isEmpty else { continue }
            candidates.append(index)
        }
        guard !candidates.isEmpty else { return }
        let owners = Self.contentOwners(nodes, selected: selected, context: context)
        for index in candidates where owners.contains(index) {
            readingText.insert(index)
            selected.insert(index)
            incompleteContent.remove(index)
            if let row = context.row[index], let table = context.table[row] {
                rows.insert(row)
                selected.formUnion([table, row])
            }
        }
    }

    private static func contentOwners(
        _ nodes: [AXNode], selected: Set<Int>, context: AXListContext
    ) -> Set<Int> {
        var children = [Int](repeating: 0, count: nodes.count)
        // A foreground control in a different pane cannot establish that a
        // background document is being read. Anchor each scrolling area locally.
        var viewport = [Int?]()
        var active = Set<Int>()
        var excluded = Set<Int>()
        for node in nodes {
            if let parent = node.parent { children[parent] += 1 }
            if node.role == "keyboard" || node.attributes["externalProcessReference"] as? Bool == true
                || node.parent.map(excluded.contains) == true
                || AXPresentationTraits(node).contains(.secureTextField) {
                excluded.insert(node.index)
                viewport.append(nil)
                continue
            }
            let container = ["scroll_view", "web_view", "table", "collection_view"].contains(node.role)
            let scope = container ? node.index : node.parent.flatMap { viewport[$0] }
            viewport.append(scope)
            if let scope, selected.contains(node.index), !context.hidden[node.index],
               node.attributes["visible"] as? Bool == true { active.insert(scope) }
        }
        var composite = Set<Int>()
        var owners = Set<Int>()
        for node in nodes.reversed() {
            let index = node.index
            let missing = (node.attributes["reportedChildCount"] as? Int ?? 0) > children[index]
            let independent = !missing && !composite.contains(index)
            if independent, let scope = viewport[index], active.contains(scope) {
                owners.insert(index)
            }
            if let parent = node.parent,
               !independent || excluded.contains(index) || !node.label.isEmpty || node.value != nil
                || node.isControlForListFields
                || !["group", "unknown", "text"].contains(node.role) {
                composite.insert(parent)
            }
        }
        return owners
    }
}

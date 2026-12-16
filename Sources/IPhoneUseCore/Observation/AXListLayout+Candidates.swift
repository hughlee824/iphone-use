import Foundation

extension AXListLayout {
    mutating func retainDistinctCandidates(_ nodes: [AXNode], screen: CGRect, responder: [Int]?) -> String? {
        let context = AXListContext(nodes, selected: selected, screen: screen)
        incompleteContent = Self.incompleteAggregates(nodes, context: context)
        for index in selected {
            let frame = PresentedAX.rect(nodes[index].attributes["frame"])
            let bounds = context.bounds[index]
            if context.hidden[index] || bounds.isEmpty || (frame == nil && context.row[index] != nil) {
                selected.remove(index)
                continue
            }
            if includeFrame(frame, bounds: bounds, index: index), context.row[index] == index {
                rows.insert(index)
            }
        }
        let redundant = duplicateBranches(nodes, context: context)
        selected.subtract(redundant)
        // Only name the surviving editor when all its other paths folded, never when one was hidden.
        guard let responder, responder.count > 1, let first = responder.first, selected.contains(first),
              responder.dropFirst().allSatisfy(redundant.contains),
              responder.allSatisfy({ index in
                  nodes.indices.contains(index) && nodes[index].attributes["visible"] as? Bool == true
                      && nodes[index].enabled != false && clips[index] == nil
                      && PresentedAX.rect(nodes[index].attributes["frame"]) != nil
              }) else { return nil }
        return nodes[first].ref
    }

    // Aliases can have different exposed bounds or different owners. Compare whole branches
    // after clipping so a child never loses its parent or moves to another list row.
    private func duplicateBranches(_ nodes: [AXNode], context: AXListContext) -> Set<Int> {
        var children = Array(repeating: [Int](), count: nodes.count)
        for node in nodes { if let parent = node.parent { children[parent].append(node.index) } }
        func fields(_ index: Int) -> NSDictionary {
            nodes[index].attributes.filter { !["index", "parent", "ref"].contains($0.key) } as NSDictionary
        }
        func equivalent(_ lhs: Int, _ rhs: Int) -> Bool {
            nodes[lhs].role == nodes[rhs].role && fields(lhs).isEqual(fields(rhs))
                && selected.contains(lhs) == selected.contains(rhs) && clips[lhs] == clips[rhs]
                && rows.contains(lhs) == rows.contains(rhs)
                && incompleteContent.contains(lhs) == incompleteContent.contains(rhs)
                && children[lhs].elementsEqual(children[rhs], by: equivalent)
        }
        var omitted = Set<Int>()
        var owners = Array(repeating: -1, count: nodes.count)
        var first: [String: Int] = [:]
        for node in nodes {
            let index = node.index
            if let parent = node.parent, omitted.contains(parent) {
                omitted.insert(index)
                continue
            }
            let owner = node.parent.map { owners[$0] } ?? -1
            let boundary = selected.contains(index) || !["group", "unknown"].contains(node.role)
                || context.clipsDescendants(node) || node.isControlForListFields || !node.label.isEmpty
                || !node.identifier.isEmpty || node.value != nil || node.enabled == false
            owners[index] = boundary ? index : owner
            // An unqueried parent may be an alias too. Fold its visible descendants only as a whole.
            guard boundary, let element = node.attributes["nativeElement"] as? [String: Any],
                  let pid = element["pid"] as? Int, pid > 0,
                  let object = element["objectID"] as? String, UInt64(object) != nil else { continue }
            let key = "\(owner)/\(pid)/\(object)"
            if let previous = first[key], equivalent(previous, index) {
                omitted.insert(index)
            } else {
                first[key] = index
            }
        }
        return omitted
    }
}

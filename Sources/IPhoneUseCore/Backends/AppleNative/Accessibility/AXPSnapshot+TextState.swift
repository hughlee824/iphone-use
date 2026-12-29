import Foundation

extension AXPSnapshot {
    // Keep transient text evidence out of identity comparisons and cached native attributes.
    static func annotateEditors(_ nodes: inout [AXNode], screen: CGRect, collection: [String: Any]) -> Range<Int>? {
        var selection: Range<Int>?
        let complete = collection["visibilityCoverage"] as? String == "semantic_candidates"
            && collection["omittedSupplementalCandidateCount"] as? Int == 0
        for index in nodes.indices {
            let node = nodes[index]
            guard ["text_field", "text_view", "search_field"].contains(node.role),
                  var native = node.attributes["nativeAttributes"] as? [String: Any] else { continue }
            var fields = node.attributes
            let state = complete ? editorState(node, native: native, in: nodes, screen: screen) : "unknown"
            fields["textState"] = state
            if state == "nonempty", let value = node.value as? String,
               textRange(native["2216"]) == 0..<value.utf16.count {
                selection = textRange(native["2005"])
            }
            for key in ["2216", "2005", "5043", "valueMatchesPlaceholder"] { native.removeValue(forKey: key) }
            fields["nativeAttributes"] = native
            nodes[index] = AXNode(index: index, parent: node.parent, role: node.role, attributes: fields)
        }
        return selection
    }

    private static func editorState(
        _ node: AXNode, native: [String: Any], in nodes: [AXNode], screen: CGRect
    ) -> String {
        guard node.attributes["keyboardFocus"] as? Bool == true,
              node.attributes["visible"] as? Bool == true,
              let frame = native["2003"] as? [String: Any], let bounds = rect(frame), screen.contains(bounds),
              let traits = native["2004"] as? NSNumber, CFGetTypeID(traits) != CFBooleanGetTypeID(),
              let bits = UInt64(traits.stringValue), bits & 0x1000000 == 0, // secure text field
              let visible = textRange(native["2216"]) else { return "unknown" }

        // Only the unique responder can reach this point. Reuse the viewport rules for its entire path.
        let selected = Set(nodes.indices.filter { nodes[$0].attributes["visible"] as? Bool == true })
        let context = AXListContext(nodes, selected: selected, screen: screen)
        guard !context.hidden[node.index], !context.unlocatedRow[node.index],
              context.bounds[node.index].contains(bounds) else { return "unknown" }

        let value = native["2006"] as? String
        guard native["2006"] == nil || value != nil else { return "unknown" }
        if !visible.isEmpty {
            // The visible range may cover only part of a scrolled document.
            if let value, visible.upperBound > value.utf16.count { return "unknown" }
            return "nonempty"
        }
        guard visible.lowerBound == 0, native["2005"] == nil || textRange(native["2005"]) == 0..<0
        else { return "unknown" }
        guard let value, !value.isEmpty else { return "empty" }
        guard let match = native["valueMatchesPlaceholder"] as? NSNumber,
              CFGetTypeID(match) == CFBooleanGetTypeID(), match.boolValue else { return "unknown" }
        return "empty"
    }

    private static func textRange(_ value: Any?) -> Range<Int>? {
        let limit = Int(Int32.max) - 1
        guard let range = value as? [String: Any],
              let start = integer(range["location"], maximum: limit),
              let length = integer(range["length"], maximum: limit - start) else { return nil }
        return start..<(start + length)
    }
}

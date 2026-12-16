import Foundation

extension NativeTextResponder {
    struct InsertAlias: Equatable {
        let index: Int
        let window: String
    }

    static func focusedInsert(_ capture: CapturedObservation) -> Self? {
        let metadata = capture.metadata
        guard capture.hasDeduplicatedCandidates,
              metadata["displayRotation"] as? String == "rot0", metadata["nativeRotation"] as? String == "rot0",
              let screen = PresentedAX.rect(metadata["screenFrame"]),
              let collection = metadata["axCollection"] as? [String: Any],
              collection["responderAliases"] != nil,
              let cleanup = metadata["axCleanup"] as? [String: Any],
              let bundle = metadata["axApplicationBundleId"] as? String else { return nil }
        return focusedInsert(nodes: capture.nodes, collection: collection, screen: screen,
                             cleanup: cleanup, bundle: bundle)
    }

    // Resolve the system responder independently on each read. Never parse the compact hint
    // or carry a node index across observations. A live read may have just one path left.
    static func focusedInsert(nodes: [AXNode], collection: [String: Any], screen: CGRect,
                              cleanup: [String: Any], bundle: String) -> Self? {
        guard collection["unknownVisibilityCandidateCount"] as? Int == 0,
              collection["omittedSupplementalCandidateCount"] as? Int == 0 else { return nil }
        let coverage = collection["visibilityCoverage"] as? String
        let deduplicated = coverage == "deduplicated_candidates" && PartialAXReason(collection) == .duplicate
        guard deduplicated || coverage == "semantic_candidates" else { return nil }
        let indices: [Int]
        if let paths = collection["responderAliases"] {
            guard deduplicated, let aliases = paths as? [Int], aliases.count > 1 else { return nil }
            indices = aliases
        } else {
            // Only live verification can reach this branch. Other controls may still be duplicated.
            indices = nodes.indices.filter { nodes[$0].attributes["keyboardFocus"] as? Bool == true }
            guard indices.count == 1 else { return nil }
        }
        guard let first = indices.first, nodes.indices.contains(first),
              let frame = rect(nodes[first]), !frame.isEmpty, screen.contains(frame),
              let window = sharedWindow(indices, nodes: nodes, frame: frame, screen: screen) else { return nil }
        return Self(node: nodes[first], cleanup: cleanup, bundle: bundle,
                    insertAlias: InsertAlias(index: first, window: window))
    }

    // Collection already checked the repeated native subtrees. Parents outside those
    // subtrees can still hide, clip, or assign the same editor to different rows.
    private static func sharedWindow(_ indices: [Int], nodes: [AXNode], frame: CGRect, screen: CGRect) -> String? {
        let visible = Set(nodes.indices.filter { nodes[$0].attributes["visible"] as? Bool == true })
        let context = AXListContext(nodes, selected: visible, screen: screen)
        guard indices.allSatisfy({ index in
            visible.contains(index) && nodes[index].attributes["attributeSource"] as? String == "axp-native-snapshot"
                && !context.hidden[index] && !context.unlocatedRow[index] && context.bounds[index].contains(frame)
        }) else { return nil }
        var paths = indices
        while let first = paths.first {
            let node = nodes[first]
            if node.role == "window" {
                guard paths.allSatisfy({ $0 == first }),
                      let token = node.attributes["nativeElement"] as? [String: Any],
                      let id = token["objectID"] as? String, let number = UInt64(id), number > 0 else { return nil }
                return id
            }
            guard paths.dropFirst().allSatisfy({ equivalent(node, nodes[$0], context: context) }) else { return nil }
            paths = paths.compactMap { nodes[$0].parent }
            guard paths.count == indices.count else { return nil }
        }
        return nil
    }

    private static func equivalent(_ lhs: AXNode, _ rhs: AXNode, context: AXListContext) -> Bool {
        if lhs.index == rhs.index { return true }
        if let token = lhs.attributes["nativeElement"] as? NSDictionary,
           token.isEqual(rhs.attributes["nativeElement"]) {
            let attributes = lhs.attributes["nativeAttributes"] as? NSDictionary
            return lhs.role == rhs.role && attributes?.isEqual(rhs.attributes["nativeAttributes"]) == true
        }
        // Distinct containers must be unlabelled layout wrappers with identical bounds.
        func layoutOnly(_ node: AXNode) -> Bool {
            ["group", "unknown"].contains(node.role) && !context.clipsDescendants(node) && !node.isControlForListFields
                && node.attributes["visible"] == nil && node.enabled != false
                && node.label.isEmpty && node.identifier.isEmpty && node.value == nil
                && (node.attributes["hint"] as? String ?? "").isEmpty
                && AXPresentationTraits(node).isDisjoint(with: [.selected, .header, .staticText, .tabBar])
        }
        return layoutOnly(lhs) && layoutOnly(rhs) && rect(lhs) != nil && rect(lhs) == rect(rhs)
    }
}

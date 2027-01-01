import Foundation

/// A read-only projection. Node references, attributes and action admission belong to the original capture.
enum StandardCompactAX {
    static let legend = "@x,y,w,h = absolute screen points from top-left; "
        + "clip = bounds after geometric clipping (| separates regions)"

    static func standaloneDocument(_ text: String) -> String {
        var document = text
        let headerEnd = document.firstIndex(of: "\n") ?? document.endIndex
        document.insert(contentsOf: "\n" + legend, at: headerEnd)
        return document
    }

    static func number(_ value: CGFloat) -> String {
        let text = String(Double(value))
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }

    static func coordinates(_ rect: CGRect) -> String {
        [rect.minX, rect.minY, rect.width, rect.height].map(number).joined(separator: ",")
    }

    static func partialDetails(_ capture: CapturedObservation) -> String {
        let reason = capture.partialAXReason?.rawValue ?? "unknown"
        let visibility = capture.hasDeduplicatedCandidates ? "deduplicated_candidates" : "unknown"
        return "reason=\(reason) visibility=\(visibility) refs=current_geometry"
    }

    private static func header(_ capture: CapturedObservation, id: String, hasUnknownVisibility: Bool) -> String {
        let metadata = capture.metadata
        var fields = ["obs=\(id)"]
        if metadata["axStatus"] as? String == "partial" {
            fields.append("ax=partial \(partialDetails(capture))")
        } else if metadata["axStatus"] as? String != "available" {
            fields.append("ax=unavailable")
            if let error = metadata["axError"] as? String {
                fields.append("reason=\(quoted(String(error.prefix(256))))")
            }
        }
        if metadata["sourceTruncated"] as? Bool == true { fields.append("truncated=true") }
        if let stability = capture.stabilityReceipt {
            if stability["stable"] as? Bool == false { fields.append("stable=false") }
            fields += stabilityEvidence(stability)
        }
        let collection = metadata["axCollection"] as? [String: Any]
        if let omitted = collection?["omittedSupplementalCandidateCount"] as? Int, omitted > 0 {
            fields.append("ax_omitted_supplemental_candidates=\(omitted)")
        }
        if hasUnknownVisibility { fields.append("[eN?]=AX visibility unknown") }
        return fields.joined(separator: " ")
    }

    static func stabilityEvidence(_ stability: [String: Any]) -> [String] {
        var fields: [String] = []
        let before = stability["beforeAX"] as? [String: Any]
        let change = stability["axFrameChange"] as? [String: Any]
        if let stable = before?["stable"] as? Bool { fields.append("stable_before_ax=\(stable)") }
        if let status = change?["status"] as? String { fields.append("ax_frame_change=\(status)") }
        if let bounds = PresentedAX.rect(change?["changedBoundsPoints"]) {
            fields.append("changed_bounds_pt=\(coordinates(bounds))")
        }
        let sampled = before ?? stability
        if sampled["stableOutsideRegion"] as? Bool == true,
            let rect = PresentedAX.rect(sampled["dynamicRegionPoints"]) {
            fields.append("stable_outside_before_ax_pt=\(coordinates(rect))")
        } else if sampled["reason"] as? String == "insufficient_capture_evidence" {
            fields.append("preview_evidence=insufficient")
        }
        if stability["previewFallback"] as? Bool == true { fields.append("preview_fallback=native") }
        return fields
    }

    static func document(_ capture: CapturedObservation, id: String) -> (lines: [String], passages: [String]) {
        let projection = PresentedAX.project(capture)
        let tabs = AXTabOwnership(capture.nodes, selected: projection.indices)
        let nodes = presentationRoles(capture.nodes, tabs: tabs)
        let screen = PresentedAX.rect(capture.metadata["screenFrame"])
        // Partial captures can clip known candidates but must never expand unqueried rows or fields.
        let viewport = capture.metadata["axStatus"] as? String == "partial" ? nil : screen
        var layout = AXListLayout(nodes, selected: projection.indices, screen: viewport, tabs: tabs)
        var responder: String?
        if capture.hasDeduplicatedCandidates, let screen {
            let collection = capture.metadata["axCollection"] as? [String: Any]
            responder = layout.retainDistinctCandidates(
                nodes, screen: screen, responder: collection?["responderAliases"] as? [Int])
        }
        let body = CompactAX.render(nodes, including: layout.selected, layout: layout)
        var info = header(capture, id: id, hasUnknownVisibility: body.hasUnknownVisibility)
        if let responder {
            info += " keyboard_focus_at_capture=\(responder)"
            if let alias = NativeTextResponder.focusedInsert(capture)?.insertAlias,
               nodes[alias.index].ref == responder {
                info += " focused_insert=\(responder)"
            }
        }
        guard !nodes.isEmpty || capture.metadata["axStatus"] as? String == "available" else { return ([info], []) }

        var root = "[app]"
        if let app = capture.metadata["axApplicationBundleId"] as? String, !app.isEmpty { root += " " + app }
        if let screen { root += " @" + coordinates(screen) }
        return ([info, root] + body.lines, body.passages)
    }

    private static func presentationRoles(_ nodes: [AXNode], tabs: AXTabOwnership) -> [AXNode] {
        let parents = Set(nodes.compactMap(\.parent))
        return nodes.map { node in
            let traits = AXPresentationTraits(node)
            let role: String
            if tabs.bars.contains(node.index) {
                role = "tab_bar"
            } else if tabs.owner[node.index] != nil {
                role = "tab"
            } else if node.role == "unknown", traits.contains(.staticText), !traits.contains(.button),
                      !(node.attributes["visible"] is Bool), !node.label.isEmpty, !parents.contains(node.index),
                      (node.attributes["reportedChildCount"] as? Int ?? 0) == 0 {
                role = "text"
            } else {
                return node
            }
            return AXNode(index: node.index, parent: node.parent, role: role, attributes: node.attributes)
        }
    }
}

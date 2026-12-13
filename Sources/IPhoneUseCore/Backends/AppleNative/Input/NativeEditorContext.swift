import Foundation

/// A single explicit switch between editors. Keep the source observation fixed
/// across the focus tap, keyboard registration and any clipboard operations.
struct NativeEditorContext {
    private struct Content: Equatable {
        let role: String
        let identifier: String
        let label: String
        let value: NSObject?
    }

    private typealias Entry = (content: Content, visible: Bool)

    struct Comparison {
        let original: Int
        let changed: Int
        let missing: Int
        let added: Int
        let complete: Bool

        var accepted: Bool { complete && changed == 0 && missing == 0 }

        // Never put field contents or AX object IDs in the receipt.
        var result: [String: Any] {
            ["original": original, "changed": changed, "missing": missing, "added": added,
             "complete": complete, "accepted": accepted]
        }
    }

    private let origin: NativeTextResponder
    private let baseline: [String: Entry]?

    init?(source: CapturedObservation, destination: NativeTextResponder) {
        guard let focused = NativeTextResponder(source),
            focused.pid == destination.pid, focused.objectID != destination.objectID,
            focused.bundle == destination.bundle, focused.lease == destination.lease,
            source.nodes.contains(where: {
                $0.attributes["keyboardFocus"] as? Bool == true && $0.attributes["visible"] as? Bool == true
            }) else { return nil }
        origin = focused
        // An ambiguous tree is still a switch. Never drop its guard and treat it as first activation.
        let collection = source.metadata["axCollection"] as? [String: Any] ?? [:]
        baseline = Self.complete(collection) ? Self.entries(source.nodes, pid: focused.pid) : nil
    }

    func sourceStillFocused(in frame: CapturedObservation) -> Bool {
        origin.sameEditor(as: NativeTextResponder(frame))
    }

    func compare(_ nodes: [AXNode], collection: [String: Any]) -> Comparison {
        guard let baseline, Self.complete(collection), let current = Self.entries(nodes, pid: origin.pid) else {
            return Comparison(original: baseline?.count ?? 0, changed: 0, missing: 0, added: 0, complete: false)
        }
        var changed = 0, missing = 0
        for (id, original) in baseline {
            // Unknown visibility can reveal a conflict, never confirm a previously visible node.
            guard let live = current[id], !original.visible || live.visible else { missing += 1; continue }
            if original.content != live.content { changed += 1 }
        }
        return Comparison(original: baseline.count, changed: changed, missing: missing,
                          added: current.keys.filter { baseline[$0] == nil }.count, complete: true)
    }

    private static func complete(_ collection: [String: Any]) -> Bool {
        collection["visibilityCoverage"] as? String == "semantic_candidates"
            && (collection["omittedSupplementalCandidateCount"] as? Int ?? 0) == 0
    }

    private static func isText(_ node: AXNode) -> Bool {
        if ["text", "text_field", "search_field", "text_view"].contains(node.role) { return true }
        guard !["key", "keyboard"].contains(node.role), !node.isControlForListFields else { return false }
        let traits = AXPresentationTraits(node)
        return traits.contains(.header) || traits.contains(.staticText)
    }

    private static func entries(_ nodes: [AXNode], pid: Int) -> [String: Entry]? {
        var entries: [String: Entry] = [:]
        for node in nodes where node.attributes["externalProcessReference"] as? Bool != true {
            let visible = node.attributes["visible"] as? Bool == true
            // An unresolved candidate already has an identity. A later visibility result must
            // not turn a changed title into a new banner. Unqueried structure is out of scope.
            guard visible || (node.attributes["candidateVisibilityUnknown"] as? Bool == true
                && (!node.label.isEmpty || node.value != nil)), isText(node) else { continue }
            guard let token = node.attributes["nativeElement"] as? [String: Any],
                token["pid"] as? Int == pid, let id = token["objectID"] as? String,
                let number = UInt64(id), number > 0, entries[id] == nil else { return nil }
            entries[id] = (Content(role: node.role, identifier: node.identifier, label: node.label,
                                   value: node.value as? NSObject), visible)
        }
        return entries
    }
}

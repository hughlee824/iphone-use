import Foundation

/// A preference for one subsequent edit, scoped to continuous observed
/// focus. This is never used as an input target or a retry instruction.
struct NativeClippedEdit {
    private let editor: NativeTextResponder
    private let display: UInt64
    private let uniqueID: String?

    init?(editor: NativeTextResponder, context: [String: Any]) {
        guard let display = context["displayID"] as? UInt64 else { return nil }
        self.editor = editor
        self.display = display
        uniqueID = context["displayUniqueID"] as? String
    }

    func matches(_ current: NativeTextResponder?, context: [String: Any]) -> Bool {
        display == context["displayID"] as? UInt64 && uniqueID == context["displayUniqueID"] as? String
            && editor.sameEditor(as: current)
    }

    func matches(_ capture: CapturedObservation) -> Bool {
        matches(NativeTextResponder(capture, use: .focusedEditor), context: capture.metadata)
    }
}

extension NativeTextResponder {
    /// Only use the same already sampled keyboard and editor. A stale
    /// counter, missing AX or several different counters leave auto intact.
    func space(in nodes: [AXNode], selection: Range<Int>?) -> TextInputSpace? {
        guard let focus = AXNode.keyboardFocus(in: nodes),
              let element = focus.attributes["nativeElement"] as? [String: Any],
              element["pid"] as? Int == pid, element["objectID"] as? String == objectID else { return nil }
        let original = focus.attributes["textState"] as? String == "empty" ? "" : focus.value as? String
        let nearby = field.cgRect.insetBy(dx: -64, dy: -max(24, 1.5 * field.cgRect.height))
        let labels = nodes.compactMap { node -> String? in
            guard node.role == "text", node.attributes["visible"] as? Bool == true,
                  node.confirmedLocalProcessID == pid, node.attributes["hidden"] as? Bool != true,
                  node.attributes["structurallyHidden"] as? Bool != true,
                  let rect = Self.rect(node), nearby.intersects(rect) else { return nil }
            return node.label
        }
        return TextInputSpace(labels: labels, original: original, selection: selection)
    }
}

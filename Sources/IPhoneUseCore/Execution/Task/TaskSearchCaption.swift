import Foundation
import IPhoneUseRunnerSupport

/// Supplement the label on a visible row with its search glyph and title
/// bounds. Descendants with no visibility verdict are never control handles.
struct TaskSearchCaption: Codable {
    let glyph: ScreenRect
    let title: ScreenRect

    static func project(_ nodes: [AXNode]) -> [Int: Self] {
        guard let field = AXNode.keyboardFocus(in: nodes), field.role == "search_field",
              let text = field.value as? String, !text.isEmpty, let process = owner(field) else { return [:] }
        let key = TaskString.key(text)
        let rows = nodes.filter { row in
            guard row.role == "cell", row.attributes["visible"] as? Bool == true else { return false }
            let label = TaskString.key(row.label)
            return label == key || TaskSearchPhrase.joined(key, matches: label)
        }
        // Project each row separately. The target resolver coalesces aliases
        // at the same point and keeps different physical targets distinct.
        var cues: [Int: Self] = [:]
        for row in rows where owner(row) == process && row.value == nil {
            guard let box = NativeTextResponder.rect(row) else { continue }
            let label = TaskString.key(row.label)
            cues[row.index] = checkChildren(nodes, of: row, box: box, process: process, key: label)
        }
        return cues
    }

    private static func checkChildren(_ nodes: [AXNode], of row: AXNode, box: CGRect,
                                      process: Int, key: String) -> Self? {
        var branch: Set<Int> = [row.index]
        var glyph: CGRect?
        var title: CGRect?
        for item in nodes where item.parent.map(branch.contains) == true {
            guard owner(item) == process, item.value == nil, item.enabled == nil,
                  let rect = NativeTextResponder.rect(item) else { return nil }
            branch.insert(item.index)
            switch item.role {
            case "group": continue
            case "image" where glyph == nil && TaskTarget.isSearch(item.label): glyph = rect
            case "text", "static_text":
                guard title == nil, TaskString.key(item.label) == key else { return nil }
                title = rect
            case "unknown" where item.label.isEmpty && rect.height <= 2: continue
            default: return nil
            }
        }
        guard let glyph, let title, box.contains(glyph), box.contains(title),
              glyph.maxX <= title.minX + 2, abs(glyph.midY - title.midY) <= 8 else { return nil }
        return Self(glyph: ScreenRect(glyph), title: ScreenRect(title))
    }

    private static func owner(_ node: AXNode) -> Int? {
        let attrs = node.attributes
        guard attrs["visible"] as? Bool != false, attrs["hidden"] as? Bool != true,
              attrs["externalProcessReference"] as? Bool == false,
              attrs["candidateVisibilityUnknown"] as? Bool != true,
              (attrs["hint"] as? String ?? "").isEmpty else { return nil }
        return node.nativeObject?.pid
    }
}

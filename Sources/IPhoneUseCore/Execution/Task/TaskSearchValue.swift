import Foundation
import IPhoneUseRunnerSupport

/// A custom toolbar can report its text as "unknown". Only the confirmed
/// responder can supply the text. An absent value alone never means empty.
enum TaskSearchValue {
    static func current(_ editor: AXNode, in nodes: [AXNode]) -> String? {
        guard editor.attributes["keyboardFocus"] as? Bool == true,
              ["text_view", "text_field"].contains(editor.role), editor.enabled != false,
              editor.attributes["attributeSource"] as? String == "axp-native-snapshot",
              editor.attributes["hidden"] as? Bool != true, editor.attributes["visible"] as? Bool != false,
              editor.attributes["externalProcessReference"] as? Bool != true,
              let attributes = editor.attributes["nativeAttributes"] as? TaskReply,
              let box = NativeTextResponder.rect(editor) else { return nil }
        let state = editor.attributes["textState"] as? String
        if state == "empty" { return "" }
        // AXNode.value normalizes a zero-length string to nil. The native
        // attributes can still report an explicit empty value after Clear.
        if state != "nonempty", attributes["2006"] as? String == "", editor.value == nil { return "" }
        if let text = editor.value as? String {
            guard state != "nonempty" || !text.isEmpty,
                  (attributes["2006"] as? String)?.utf8.elementsEqual(text.utf8) == true else { return nil }
            return text
        }
        guard state == nil || state == "unknown", attributes["2006"] == nil,
              let parent = editor.parent, editor.value == nil else { return nil }
        let placeholders = nodes.filter { item in
            guard item.parent == parent, ["text", "static_text"].contains(item.role), !item.label.isEmpty,
                  item.attributes["visible"] as? Bool != false, item.attributes["hidden"] as? Bool != true,
                  item.attributes["candidateVisibilityUnknown"] as? Bool != true,
                  let label = NativeTextResponder.rect(item) else { return false }
            return abs(label.minX - box.minX) <= 3 && abs(label.midY - box.midY) <= 3
                && label.width > 0 && label.height <= box.height + 4
        }
        guard let first = placeholders.first, placeholders.allSatisfy({
            $0.label == first.label && NativeTextResponder.rect($0) == NativeTextResponder.rect(first)
        }) else { return nil }
        return ""
    }
}

extension TaskSearchAccessory {
    static func field(_ editor: AXNode, nodes: [AXNode], rect: CGRect) -> TaskElement {
        let text = TaskSearchValue.current(editor, in: nodes)
        let state = text.map { $0.isEmpty ? "empty" : "nonempty" } ?? "unknown"
        return TaskElement(ref: editor.ref, role: editor.role, label: editor.label, rect: ScreenRect(rect),
                           identifier: editor.identifier, value: text, focused: true, state: state,
                           identity: editor.nativeObject?.taskIdentity)
    }
}

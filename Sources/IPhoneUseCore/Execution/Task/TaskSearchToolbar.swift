import Foundation
import IPhoneUseRunnerSupport

extension TaskSearchAccessory {
    // A custom keyboard may mark its action key as offscreen. Treat its role
    // only as corroboration for a separately visible, same-process button.
    static func alternative(_ nodes: [AXNode], keys: [AXNode], editor: AXNode,
                            button: CGRect, screen: CGRect) -> Toolbar? {
        guard let traits = (editor.attributes["nativeAttributes"] as? TaskReply)?["2004"] as? NSNumber,
              CFGetTypeID(traits) != CFBooleanGetTypeID(), traits.uint64Value & 0x1000000 == 0,
              let process = editor.processIDUnlessExternal,
              !nodes.contains(where: {
                  $0.role == "key" && SystemKeyboard.submitKeys.contains(TaskString.key($0.label))
              })
        else { return nil }
        let actions = nodes.filter {
            guard $0.role == "button", let box = NativeTextResponder.rect($0),
                  $0.attributes["hidden"] as? Bool != true, abs(box.midY - button.midY) < 12 else { return false }
            return box.intersects(button) || SystemKeyboard.submitKeys.contains(TaskString.key($0.label))
        }
        guard !actions.isEmpty, actions.allSatisfy({
            TaskTarget.isSearch($0.label) && $0.processIDUnlessExternal == process &&
                NativeTextResponder.rect($0) == button
        }) else { return nil }
        if keys.isEmpty { return .readback }
        let hints = nodes.filter {
            guard $0.role == "key", TaskTarget.isSearch($0.label), $0.enabled != false,
                  $0.attributes["hidden"] as? Bool != true, let box = NativeTextResponder.rect($0),
                  !box.isEmpty, screen.contains(box), box.minY > screen.midY else { return false }
            return keys.contains { key in
                guard let other = NativeTextResponder.rect(key) else { return false }
                return screen.contains(other) && box.maxY > other.midY && box.minY < other.midY
            }
        }
        return hints.count == 1 ? .visual : nil
    }
}

extension TaskFrame {
    /// The system keyboard already identifies the focused responder's Return action.
    /// A separate in-app Search button is optional, even with the soft keys hidden.
    var searchReturnEditor: TaskElement? {
        guard inputKeyboard?.searchAction == true else { return nil }
        return (searchHint ?? searchEcho)?.responder
            ?? elements.first { $0.focused && $0.isEditor && $0.role != "search_field" }
    }

}

extension TaskPage {
    /// The current projection already pairs the focused custom editor with
    /// its adjacent Search action for keyboards without a Search key.
    func searchButton(_ field: TaskElement) -> TaskTarget? {
        guard field.focused, let hint = editingHint ?? confirmedEcho,
              let editor = hint.responder, editor.ref == field.ref,
              let box = hint.submit?.cgRect else { return nil }
        let point = CGPoint(x: box.midX, y: box.midY)
        return TaskTarget(point: point, source: "ax_inline", label: "Search")
    }
}

import Foundation

/// Derived only from a previously observed, unambiguous editor. The plan never supplies
/// proof of focus. That proof still comes from the last live responder read before input.
struct NativeEditorCheck {
    let lease: String
    let empty: Bool

    init?(source: CapturedObservation, editor: NativeTextResponder, mode: String?, expected: String?,
          switching: Bool) {
        let searchInsertion = expected == "" && editor.role == "search_field"
        guard !switching, expected == nil || searchInsertion, mode == "insert", editor.insertAlias == nil,
              editor == NativeTextResponder(source),
              let field = source.nodes.first(where: { $0.attributes["keyboardFocus"] as? Bool == true }),
              field.attributes["visible"] as? Bool == true, field.enabled != false,
              let state = field.attributes["textState"] as? String, ["empty", "nonempty"].contains(state),
              !searchInsertion || state == "empty"
        else { return nil }
        lease = editor.lease
        empty = state == "empty"
    }

    func joinsRegistration(stage: String, input: NativeTextInput?) -> Bool {
        // A paste has its own independent check after staging. Plain key input can share
        // registration and dispatch checks only for an already focused, empty editor.
        switch input {
        case .keyboard, .composition: return stage == "before_input" && empty
        case .pasteboard: return stage == "before_clipboard"
        default: return false
        }
    }
}

extension AppleInputAttempt {
    var editorCheck: NativeEditorCheck? {
        guard backend.adaptiveExecution, action.kind == "type", action.toolbarSearchText == nil,
              target.focusedTextContext != nil,
              let editor = target.textEditor, let source = target.textSource else { return nil }
        return NativeEditorCheck(source: source, editor: editor, mode: action.fields["mode"] as? String,
                                 expected: action.expectedText, switching: editorContext != nil || focusTapQueued)
    }
}

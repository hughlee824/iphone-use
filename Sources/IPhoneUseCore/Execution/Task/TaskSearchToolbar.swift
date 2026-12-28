import Foundation
import IPhoneUseRunnerSupport

extension TaskSearchAccessory {
    static let conflictingKeys: Set<String> = ["send", "post", "发送", "傳送", "送出", "发布", "發佈", "submit"]

    // A custom keyboard may mark its action key as offscreen. Treat its role
    // only as corroboration for a separately visible, same-process button.
    static func alternative(_ nodes: [AXNode], keys: [AXNode], editor: AXNode,
                            button: CGRect, screen: CGRect) -> Toolbar? {
        guard let traits = (editor.attributes["nativeAttributes"] as? TaskReply)?["2004"] as? NSNumber,
              CFGetTypeID(traits) != CFBooleanGetTypeID(), traits.uint64Value & 0x1000000 == 0,
              let process = editor.processIDUnlessExternal,
              !nodes.contains(where: { $0.role == "key" && conflictingKeys.contains(TaskString.key($0.label)) })
        else { return nil }
        let actions = nodes.filter {
            guard $0.role == "button", let box = NativeTextResponder.rect($0),
                  $0.attributes["hidden"] as? Bool != true, abs(box.midY - button.midY) < 12 else { return false }
            return box.intersects(button) || conflictingKeys.contains(TaskString.key($0.label))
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
    /// A hardware keyboard can push the software Search key off screen.
    /// Its action still belongs to this responder. Never tap the hidden key.
    var toolbarReturn: TaskElement? {
        guard inputKeyboard?.searchAction == true, let hint = searchHint ?? searchEcho,
              hint.toolbar != nil || hint.suggestions == nil, hint.submit != nil else { return nil }
        return hint.responder
    }

    /// Resolve a private keyboard command from the host's own projection.
    /// Neither a second crop of the button nor a new scan of the candidate
    /// strip can improve the identification of this frozen observation.
    func bindSearchInput(_ action: DeviceAction, editor: NativeTextResponder) throws {
        if let candidate = action.taskSearchCandidate {
            guard let choices = inputKeyboard?.choices, choices.contains(candidate),
                  choices.allSatisfy({ $0.key != candidate.key || $0 == candidate })
            else { throw TaskPlan.invalid }
        }
        guard let expected = action.toolbarSearchText else { return }
        let prior = action.taskSearchRefinement ? searchEcho : nil
        guard let hint = searchHint ?? prior, hint.field.matches(editor.field),
              hint.suggestions == nil || (action.taskSearchEdit && hint.toolbar != nil),
              hint.responder?.value?.utf8.elementsEqual(expected.utf8) == true else { throw TaskPlan.invalid }
    }
}

extension TaskPage {
    /// The current projection already pairs the focused custom editor with
    /// its adjacent Search action for keyboards without a Search key.
    func searchButton(_ field: TaskElement) -> TaskTarget? {
        guard field.focused, let hint = editingHint ?? confirmedEcho,
              let editor = hint.responder, editor.ref == field.ref,
              hint.toolbar != nil || (hint.suggestions == nil && searchKey),
              let box = hint.submit?.cgRect else { return nil }
        let point = CGPoint(x: box.midX, y: box.midY)
        return TaskTarget(point: point, source: "ax_inline", label: "Search")
    }

    func toolbarSubmission(_ field: TaskElement) throws -> TaskTarget {
        guard let target = searchButton(field), clear(target.point) else { throw TaskPage.noSearch }
        // A custom text view can share its action slot with Send. Look for
        // a conflicting action only on the frame we are about to touch.
        if !frame.elements.contains(where: {
            $0.role == "button" && TaskTarget.isSearch($0.label) && $0.box.contains(target.point)
        }), let box = (editingHint ?? confirmedEcho)?.submit?.cgRect,
           let image = try? vision(wait: 0.55), image.lines.contains(where: {
               box.contains(CGPoint(x: $0.box.midX, y: $0.box.midY)) && TaskTarget.sensitive($0.text)
           }) { throw TaskTarget.unsafe }
        return target
    }

    func visualSearchButton(_ field: TaskElement, hint: TaskSearchAccessory) throws -> TaskTarget? {
        guard !frame.partial, !frame.interrupted, let kind = hint.toolbar,
              kind == .visual || (kind == .readback && (confirmedEcho != nil || refinement != nil)),
              let live = hint.responder, live.ref == field.ref, live.identity != nil, live.identity == field.identity,
              hint.field.matches(field.rect), let box = hint.submit?.cgRect, try showsSearchBar(hint)
        else { return nil }
        let point = CGPoint(x: box.midX, y: box.midY)
        guard clear(point), !sponsored(box) else { return nil }
        return TaskTarget(point: point, source: "ocr_inline", label: "Search")
    }
}

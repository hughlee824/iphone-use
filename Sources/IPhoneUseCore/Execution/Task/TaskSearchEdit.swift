import Foundation
import IPhoneUseRunnerSupport

/// Evidence of an edit, never an input target. No page, screenshot or
/// executable reference is kept for the next action.
struct TaskSearchEdit {
    private let observation: String
    private let display: String
    private let bundle: String?
    private let lease: String?
    private let role: String
    private let identity: String?
    private let identifier: String
    private let rect: ScreenRect
    private let focusedBefore: Bool
    private let toolbar: Bool
    private let before: String
    private let text: String
    private var releasedEdit = false
    private var directInsert = false

    init(source: TaskPage, field: TaskElement, before: String, text: String) {
        observation = source.frame.observation
        display = source.frame.display
        bundle = source.frame.bundle
        lease = source.frame.axLease
        let toolbarEditor = (source.editingHint ?? source.frame.searchEcho)?.responder
        toolbar = field.identity != nil && toolbarEditor?.identity == field.identity
        role = field.role
        identity = field.identity
        identifier = field.identifier
        rect = field.rect
        focusedBefore = field.focused && field.value?.utf8.elementsEqual(before.utf8) == true
        self.before = before
        self.text = text
    }

    mutating func transaction(_ facts: TaskReply, keystrokes: String? = nil) throws -> String? {
        let released = facts["transportStatus"] as? String == "sent"
            && facts["sourceObservationID"] as? String == observation
            && facts["keyboardReleaseQueued"] as? Bool == true
            && facts["writeUncertain"] as? Bool != true && facts["cleanup"] == nil
            && focusedBefore && !before.utf8.elementsEqual(text.utf8)
        guard let raw = facts["pasteboard"] else {
            let typed = keystrokes ?? text
            let method = facts["textInputMethod"] as? String
            let ascii = method == "ascii-hid" && typed.utf8.allSatisfy { $0 < 128 }
                && facts["charactersQueued"] as? Int == typed.utf8.count
            let composed = method == "ime-hid" && keystrokes == nil && (facts["charactersQueued"] as? Int ?? 0) > 0
                && (facts["composition"] as? [String: Int])?["segments"] ?? 0 > 0
            releasedEdit = released && (ascii || composed)
                && facts["pasteShortcutQueued"] == nil
                && (before.isEmpty || facts["editingShortcutQueued"] as? Bool == true)
                && facts["textMode"] as? String == (before.isEmpty ? "insert" : "replace")
            directInsert = releasedEdit && before.isEmpty && facts["editingShortcutQueued"] as? Bool != true
                && facts["focusTapQueued"] as? Bool != true
            return nil
        }
        guard let paste = raw as? TaskReply, paste["restorePending"] as? Bool == true,
              paste["writeUncertain"] as? Bool == false, paste["ownershipConfirmed"] as? Bool == true,
              paste["sourceObservationID"] as? String == observation,
              let token = paste["transactionID"] as? String, UUID(uuidString: token) != nil else {
            throw IPhoneUseError("task_clipboard_uncertain", "Inspect clipboard ownership and any pending write")
        }
        releasedEdit = released && facts["pasteShortcutQueued"] as? Bool == true
        return token
    }

    // Reconnection invalidates references, not text already written. A
    // fresh responder must own that value, including on a hidden keyboard.
    private func sameEditor(_ item: TaskElement, on page: TaskPage) -> Bool {
        let frame = page.frame
        guard frame.observation != observation, !frame.interrupted, !frame.visual,
              frame.display == display, bundle != nil, frame.bundle == bundle,
              item.focused, !item.disabled, item.role == role,
              !frame.elements.contains(where: { $0.focused && $0.ref != item.ref }) else { return false }
        if frame.axLease != lease {
            guard releasedEdit, lease?.isEmpty == false, frame.axLease?.isEmpty == false,
                  identity != nil, rect.matches(item.rect), identifier == item.identifier,
                  frame.bounds.contains(item.center), !frame.partial else { return false }
        }
        guard let identity else { return page.canEditSearch(item) }
        return item.identity == identity
    }

    func echo(on page: TaskPage, delegated: Bool = true) -> TaskElement? {
        if !delegated {
            guard let live = try? page.searchField(), live.focused, page.canEditSearch(live), matches(live)
            else { return nil }
            return live
        }
        if let field = page.enteredSearch, matches(field), field.identity == identity { return field }
        let frame = page.frame
        if toolbar, !frame.hasKeys, frame.searchHint == nil,
           let hint = frame.searchEcho, hint.toolbar == .readback, let live = hint.responder,
           live.rect.matches(rect), sameEditor(live, on: page), matches(live) {
            // The inline action is located independently on this new page.
            page.confirmedEcho = hint
            page.enteredSearch = live
            return live
        }
        guard let live = try? page.searchField(), sameEditor(live, on: page), matches(live) else { return nil }
        page.enteredSearch = live
        return live
    }

    func clearedEditor(on page: TaskPage) -> TaskElement? {
        guard releasedEdit, identity != nil,
              let item = page.frame.searchEcho?.responder ?? (try? page.searchField()),
              sameEditor(item, on: page), item.value == "", item.state == "empty" else { return nil }
        return item
    }

    func markedEditor(on page: TaskPage) -> TaskElement? {
        guard releasedEdit, identity != nil,
              let item = page.frame.searchEcho?.responder ?? (try? page.searchField()),
              sameEditor(item, on: page), item.state == "nonempty" else { return nil }
        return item
    }

    func joinedEcho(on page: TaskPage) -> TaskElement? {
        guard directInsert, role == "search_field", identity != nil,
              let live = try? page.searchField(), sameEditor(live, on: page),
              live.state == "nonempty", let value = live.value,
              TaskSearchPhrase.joined(value, matches: text) else { return nil }
        return live
    }

    private func matches(_ item: TaskElement) -> Bool {
        item.state == "nonempty" && item.value?.utf8.elementsEqual(text.utf8) == true
    }

    func delayed(on page: TaskPage) -> Bool {
        if let item = page.frame.searchEcho?.responder ?? (try? page.searchField()) {
            return sameEditor(item, on: page) && (item.value == before || item.state == "unknown")
        }
        return !page.frame.interrupted && !page.frame.elements.contains(where: \.focused)
            && (page.frame.partial || !page.frame.stable || !page.frame.hasKeys)
    }
}

extension TaskExecution {
    func confirmEdit(_ edit: TaskSearchEdit, on initial: TaskPage, allowReadback: Bool) throws -> TaskPage {
        var page = initial
        for attempt in 0...1 {
            if edit.echo(on: page, delegated: controller?.entry == .delegated) != nil {
                lastInputUnresolved = false
                return page
            }
            guard allowReadback, attempt == 0, edit.delayed(on: page) else { break }
            page = try refresh(page)
        }
        throw IPhoneUseError("task_query_unconfirmed", "Inspect the editor and input receipt. Do not retype.")
    }
}

import Foundation
import IPhoneUseRunnerSupport

/// Evidence of an edit, never an input target. No page, screenshot or
/// executable reference is kept for the next action.
struct TaskSearchEdit {
    private let observation: String
    private let display: String
    private let bundle: String?
    private let lease: String?
    private let role: String?
    private let identity: String?
    private let identifier: String?
    private let rect: ScreenRect?
    private let focusedBefore: Bool
    private let toolbar: Bool
    private let before: String?
    private let text: String
    private var releasedEdit = false

    init(source: TaskPage, field: TaskElement?, before: String?, text: String) {
        observation = source.frame.observation
        display = source.frame.display
        bundle = source.frame.bundle
        lease = source.frame.axLease
        let toolbarEditor = (source.editingHint ?? source.frame.searchEcho)?.responder
        toolbar = field?.identity != nil && toolbarEditor?.identity == field?.identity
        role = field?.role
        identity = field?.identity
        identifier = field?.identifier
        rect = field?.rect
        focusedBefore = field?.focused == true && before.map { field?.hasExactValue($0) } == true
        self.before = before
        self.text = text
    }

    mutating func transaction(_ facts: TaskReply, keystrokes: String? = nil) throws -> KeyboardPasteReceipt? {
        let released = facts["transportStatus"] as? String == "sent"
            && facts["sourceObservationID"] as? String == observation
            && facts["keyboardReleaseQueued"] as? Bool == true
            && facts["writeUncertain"] as? Bool != true && facts["cleanup"] == nil
        guard let raw = facts["pasteboard"] else {
            let typed = keystrokes ?? text
            let method = facts["textInputMethod"] as? String
            let ascii = method == "ascii-hid" && typed.utf8.allSatisfy { $0 < 128 }
                && facts["charactersQueued"] as? Int == typed.utf8.count
            let composed = method == "ime-hid" && keystrokes == nil && (facts["charactersQueued"] as? Int ?? 0) > 0
                && (facts["composition"] as? [String: Int])?["segments"] ?? 0 > 0
            let replaced = method == "ax-retype-hid" && facts["axValueSent"] as? Bool == true
                && facts["axSelectionSent"] as? Bool == true && facts["charactersQueued"] as? Int == 1
            releasedEdit = released && (ascii || composed || replaced)
                && facts["pasteShortcutQueued"] == nil
                && (before == "" || replaced || facts["editingShortcutQueued"] as? Bool == true)
                && facts["textMode"] as? String == (before == "" ? "insert" : "replace")
            return nil
        }
        guard let paste = raw as? TaskReply, let receipt = KeyboardPasteReceipt(paste, source: observation) else {
            throw IPhoneUseError("task_clipboard_uncertain", "Inspect clipboard ownership and any pending write")
        }
        releasedEdit = released && facts["pasteShortcutQueued"] as? Bool == true
        return receipt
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
                  identity != nil, rect?.matches(item.rect) == true, identifier == item.identifier,
                  frame.bounds.contains(item.center), !frame.partial else { return false }
        }
        guard let identity else { return item.isEditor }
        return item.identity == identity
    }

    func echo(on page: TaskPage, continuous: Bool = true) -> TaskElement? {
        if !continuous {
            guard let live = try? page.searchField(), live.focused, live.isEditor, matches(live)
            else { return nil }
            return live
        }
        if let field = page.enteredSearch, matches(field), field.identity == identity { return field }
        let frame = page.frame
        if toolbar, !frame.hasKeys, frame.searchHint == nil,
           let hint = frame.searchEcho, hint.toolbar == .readback, let live = hint.responder,
           rect?.matches(live.rect) == true, sameEditor(live, on: page), matches(live) {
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
        guard releasedEdit, let item = page.frame.searchEcho?.responder ?? (try? page.searchField()),
              item.state == "nonempty" else { return nil }
        // Only bind an unfinished IME transaction to its own responder.
        // A new command never depends on this optional evidence.
        if lease == page.frame.axLease, let identity, let other = item.identity, identity != other { return nil }
        return item
    }

    private func matches(_ item: TaskElement) -> Bool {
        item.state == "nonempty" && item.hasExactValue(text)
    }

    /// A short spelling cannot resume the full candidate selection. When
    /// the same live editor shows the partial effect, the planner can choose
    /// an independent action. The original receipt stays uncertain.
    func observedClipping(_ facts: TaskReply, on page: TaskPage) -> Bool {
        guard let hint = facts["possibleClipping"] as? [String: Int],
              let committed = hint["committedCharacters"], let letters = hint["retainedLetters"],
              facts["sourceObservationID"] as? String == observation,
              facts["afterObservationID"] as? String == page.frame.observation,
              facts["keyboardReleaseQueued"] as? Bool == true, facts["controlAvailable"] as? Bool == true,
              facts["sessionClosing"] as? Bool == false, facts["cleanup"] == nil, facts["pasteboard"] == nil,
              facts["writeUncertain"] as? Bool != true,
              let item = page.frame.searchEcho?.responder ?? (try? page.searchField()),
              sameEditor(item, on: page), let visible = item.completeValue, visible != before,
              committed >= 0, letters > 0, visible.hasPrefix(text.prefix(committed)) else { return false }
        let marked = visible.dropFirst(committed).filter { $0.isASCII || !$0.isWhitespace }
        return marked.count == letters && marked.allSatisfy { $0.isASCII && $0.isLetter }
    }

    /// A native composition can stop while looking for a candidate, after
    /// all keys were released. Recover the visible spelling only. Neither
    /// the raw receipt nor this evidence asserts conversion or submission.
    mutating func interrupted(_ step: TaskStep, facts: TaskReply, on page: TaskPage) -> TaskPendingComposition? {
        let spelling = TaskSearchKeys.singleWord(text) ? text : TaskSearchKeys.transcription(text)
        guard let spelling, before == "", focusedBefore,
              facts["textInputMethod"] as? String == "ime-hid", facts["textMode"] as? String == "insert",
              facts["sourceObservationID"] as? String == observation,
              facts["keyboardReleaseQueued"] as? Bool == true, facts["charactersQueued"] as? Int == spelling.utf8.count,
              facts["controlAvailable"] as? Bool == true, facts["sessionClosing"] as? Bool == false,
              facts["writeUncertain"] as? Bool != true, facts["cleanup"] == nil, facts["pasteboard"] == nil,
              facts["editingShortcutQueued"] as? Bool != true, facts["pasteShortcutQueued"] as? Bool != true,
              let progress = facts["composition"] as? [String: Int],
              progress["segments"] == 0, progress["selections"] == 0,
              progress["touches"] == 0 || facts["contactReleaseQueued"] as? Bool == true else { return nil }
        releasedEdit = true
        var input = TaskPendingComposition(step: step, edit: self, spelling: spelling)
        guard let editor = markedEditor(on: page), input.remaining(in: editor) != nil else { return nil }
        input.pages = KeyboardPages(expanded: (progress["expansions"] ?? 0) > 0)
        return input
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
    func confirmEdit(_ edit: TaskSearchEdit, on initial: TaskPage) throws -> TaskPage {
        var page = initial
        for attempt in 0...1 {
            if edit.echo(on: page, continuous: controller != nil) != nil {
                lastInputUnresolved = false
                return page
            }
            // A release on this command is sufficient to continue. Do not
            // require AX to echo the new value or the old editor identity.
            if consumeRelease(on: page) || !lastInputUnresolved { return page }
            guard attempt == 0, edit.delayed(on: page) else { break }
            page = try refresh(page)
        }
        throw IPhoneUseError("task_query_unconfirmed", "Inspect the current editor and the last input receipt.")
    }
}

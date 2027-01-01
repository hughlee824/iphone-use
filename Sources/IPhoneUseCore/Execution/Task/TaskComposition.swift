import Foundation
import IPhoneUseRunnerSupport

extension TaskExecution {
    func pendingSpelling(_ step: TaskStep, on page: TaskPage) -> TaskSearchKeys? {
        guard controller != nil, lastFacts["textInputMethod"] as? String == "ascii-hid",
              let input = TaskSearchKeys.pending(step.text, keyboard: page.frame.inputKeyboard) else { return nil }
        if !trace.isEmpty { trace[trace.count - 1]["progress"] = input.progress }
        return input
    }

    /// Finish an input-method transaction. Neither choosing a word nor
    /// expanding the keyboard submits a query to the application.
    func finishComposition(_ input: TaskPendingComposition, on initial: TaskPage) throws -> TaskPage {
        var input = input
        var page = initial
        let text = input.step.text
        controller?.composition = input
        if input.awaitingClear { return try resumeAfterClear(input, on: page) }
        while input.committed != text {
            guard let selection = try candidate(for: input, page: &page) else {
                if input.completed(on: page) { break }
                if let editor = input.marked(on: page), input.remaining(in: editor) != nil,
                   let keyboard = page.frame.inputKeyboard,
                   let move = input.pages.next(in: keyboard, literal: input.literal) {
                    controller?.composition = input
                    lastInputUnresolved = false
                    page = try browseCandidates(move, on: page)
                    continue
                }
                return try resolveMarked(input, on: page)
            }
            // An application can still be filtering the unfinished spelling.
            if !input.step.submit { searchEvidence = TaskSearchEvidence(text, live: true, original: page) }
            lastInputUnresolved = false
            page = try chooseCandidate(selection, on: page)
            input.committed += selection.word
            input.pages = KeyboardPages()
            controller?.composition = input
            if input.committed == text, input.edit.echo(on: page) == nil,
               input.edit.markedEditor(on: page)?.value == selection.editor.value {
                page = try refresh(page)
            }
        }
        let result = try confirmEdit(input.edit, on: page)
        controller?.composition = nil
        controller?.edits[text] = input.edit
        return result
    }

    private func browseCandidates(_ move: KeyboardPages.Movement, on page: TaskPage) throws -> TaskPage {
        switch move {
        case .expand(let rect):
            return try tap(TaskComposition.target(rect, word: nil), on: page)
        case .scroll(let grid):
            let (start, end) = KeyboardPages.drag(in: grid)
            return try send("swipe", [
                "fromX": start.x, "fromY": start.y, "toX": end.x, "toY": end.y, "holdDuration": 0.12
            ], from: page)
        }
    }

    private func candidate(for input: TaskPendingComposition, page: inout TaskPage) throws -> TaskComposition? {
        for attempt in 0...1 {
            if input.completed(on: page) { return nil }
            if let editor = input.marked(on: page) {
                if let keyboard = page.frame.inputKeyboard,
                   let choice = TaskComposition(input, editor: editor, keyboard: keyboard) { return choice }
                // A complete permutation cannot improve by waiting for another
                // candidate strip. Short prefixes still get the normal readback.
                if input.replacementValue(on: page) != nil { return nil }
            }
            // AX may still describe a shorter spelling. Read the strip
            // again, never race against an app's typeahead rows.
            if attempt == 0 { page = try refresh(page) }
        }
        return nil
    }

    private func resolveMarked(_ input: TaskPendingComposition, on page: TaskPage) throws -> TaskPage {
        guard let editor = input.marked(on: page) else { throw TaskComposition.unconfirmed }
        lastInputUnresolved = false
        if let before = input.replacementValue(on: page) {
            return try clearSpelling(input, replacing: before, editor: editor, on: page)
        }
        throw IPhoneUseError("task_composing", """
            Inspect queryContinuation and the keyboard. Use the same query to continue selection \
            without retyping, or refresh if the candidates are loading. No search was submitted.
            """)
    }

    func correctSpelling(_ input: TaskPendingComposition, replacing before: String,
                         editor: TaskElement, on page: TaskPage) throws -> TaskPage {
        var fields: TaskReply = ["text": input.spelling, "mode": before.isEmpty ? "insert" : "replace",
                                 "textMethod": "keys", "taskSearchEdit": true]
        if input.pinyin { fields["taskSearchSpelling"] = true }
        fields["toolbarSearchText"] = before
        let next = try send("type", fields, from: page)
        trace[trace.count - 1]["progress"] = "spelling_replacement"
        var proof = TaskSearchEdit(source: page, field: editor, before: before, text: input.step.text)
        _ = try proof.transaction(lastFacts, keystrokes: input.spelling)
        var corrected = TaskPendingComposition(step: input.step, edit: proof, spelling: input.spelling)
        corrected.corrections = input.corrections
        if !before.isEmpty { corrected.corrections.insert(input.normalized(before)) }
        return try finishComposition(corrected, on: next)
    }

    private func chooseCandidate(_ selection: TaskComposition, on page: TaskPage) throws -> TaskPage {
        if case .touch(let rect) = selection.action {
            return try tap(TaskComposition.target(rect, word: selection.word), on: page)
        }
        guard case .key(let key) = selection.action else { throw TaskComposition.unconfirmed }
        let fields: TaskReply = [
            "text": key, "mode": "insert", "textMethod": "keys", "taskSearchEdit": true,
            "taskSearchCandidate": selection.word, "toolbarSearchText": selection.editor.value ?? ""
        ]
        let next = try send("type", fields, from: page)
        trace[trace.count - 1]["progress"] = selection.literal ? "literal_candidate" : "pinyin_candidate"
        _ = consumeRelease(on: next)
        return next
    }
}

struct TaskComposition {
    static let unconfirmed = IPhoneUseError("task_query_unconfirmed",
                                            "Inspect the marked text and candidate list. Do not repeat input.")
    typealias Action = KeyboardSelection.Action
    let action: Action
    let word: String
    let literal: Bool
    let editor: TaskElement

    init?(_ input: TaskPendingComposition, editor: TaskElement, keyboard: SystemKeyboard) {
        guard let remaining = input.remaining(in: editor) else { return nil }
        self.editor = editor
        literal = input.literal
        guard let selection = KeyboardSelection(remaining, literal: literal, keyboard: keyboard) else { return nil }
        word = selection.word
        action = selection.action
    }

    static func target(_ box: ScreenRect, word: String?) -> TaskTarget {
        let point = CGPoint(x: box.cgRect.midX, y: box.cgRect.midY)
        return TaskTarget(point: point, source: word == nil ? "ime_expand" : "ime_candidate", label: word ?? "")
    }
}

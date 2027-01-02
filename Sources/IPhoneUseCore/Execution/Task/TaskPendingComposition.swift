import Foundation

/// Editing state survives an observation or planner turn. Never retain an
/// executable target. A query continuation resolves only the current edit.
struct TaskPendingComposition {
    let step: TaskStep
    let edit: TaskSearchEdit
    let spelling: String
    var committed = ""
    var pages = KeyboardPages()
    var awaitingClear = false
    var corrections = Set<String>()

    var literal: Bool { spelling == step.text }
    var pinyin: Bool { !literal && spelling.utf8.allSatisfy { (97...122).contains($0) } }

    func continues(_ next: TaskStep) -> Bool {
        guard next.kind == .query, next.before == nil, next.text == step.text else { return false }
        if let goal = next.inputGoal, let prior = step.inputGoal { return goal.index == prior.index }
        return true
    }

    func marked(on page: TaskPage) -> TaskElement? {
        edit.markedEditor(on: page)
    }

    func completed(on page: TaskPage) -> Bool {
        // A single syllable can look exactly like the requested word while
        // the hardware candidate strip is still offering conversions.
        if literal, committed.isEmpty, page.frame.inputKeyboard?.numbered == true,
           marked(on: page) != nil { return false }
        return edit.echo(on: page) != nil
    }

    func normalized(_ value: String) -> String { value.filter { !$0.isWhitespace && $0 != "'" } }

    // Spacing inserted by the IME identifies a spelling, never a committed
    // editor value. Selection is meaningful only after the whole run arrives.
    func remaining(in editor: TaskElement) -> Substring? {
        guard let value = editor.completeValue, value.hasPrefix(committed) else { return nil }
        let remaining = normalized(String(value.dropFirst(committed.count)))
        guard !remaining.isEmpty, spelling.hasSuffix(remaining),
              committed.isEmpty ? spelling == remaining : spelling != remaining else { return nil }
        return step.text.dropFirst(committed.count)
    }

    func replacementValue(on page: TaskPage) -> String? {
        guard committed.isEmpty, let raw = marked(on: page)?.completeValue else { return nil }
        let visible = normalized(raw)
        guard !corrections.contains(visible) else { return nil }
        // A complete, visibly reordered composition is a known result. A
        // prefix can still be arriving. Never replace an unrelated value.
        guard visible != spelling, visible.utf8.sorted() == spelling.utf8.sorted() else { return nil }
        return raw
    }

    func context(on page: TaskPage) -> TaskReply {
        var result: TaskReply = ["query": step.text, "committed": committed, "allowSuggestion": false,
                                 "alreadyTyped": true, "resumeSelectionOnly": true, "submitAfterCommit": step.submit]
        result["input"] = step.inputGoal?.index
        let keyboard = page.frame.inputKeyboard
        if awaitingClear { result["clearIssued"] = true }
        result["keyboardChoices"] = keyboard?.cells?.map(\.word) ?? keyboard?.choices.map(\.word)
        if let editor = marked(on: page) {
            result["markedText"] = editor.value
            if literal {
                result["literal"] = true
                result["literalChoiceVisible"] = keyboard.flatMap {
                    TaskComposition(self, editor: editor, keyboard: $0)
                } != nil
            }
            if replacementValue(on: page) != nil {
                result["expectedSpelling"] = spelling
            }
        }
        return result
    }
}

extension TaskController {
    /// The thread took another route. Retain evidence that keys have
    /// already been sent without suggesting a commit on the new page.
    func leaveComposition(on page: TaskPage, pending: [TaskStep]) {
        guard let input = composition, input.marked(on: page) == nil,
              !pending.contains(where: input.continues) else { return }
        edits[input.step.text] = input.edit
        bypassedLookups.insert(input.step.text)
        composition = nil
    }
}

import Foundation

/// Editing state survives an observation or planner turn. Never retain an
/// executable target. A query continuation resolves only the current edit.
struct TaskPendingComposition {
    let step: TaskStep
    let edit: TaskSearchEdit
    let spelling: String
    var committed = ""
    var pages = KeyboardPages()
    var reviewedValue: String?
    var awaitingClear = false
    var corrections = Set<String>()

    var literal: Bool { spelling == step.text }
    var pinyin: Bool { !literal && spelling.utf8.allSatisfy { (97...122).contains($0) } }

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
        guard let value = editor.value, value.hasPrefix(committed) else { return nil }
        let remaining = normalized(String(value.dropFirst(committed.count)))
        guard !remaining.isEmpty, spelling.hasSuffix(remaining),
              committed.isEmpty ? spelling == remaining : spelling != remaining else { return nil }
        return step.text.dropFirst(committed.count)
    }

    func replacementValue(on page: TaskPage) -> String? {
        guard committed.isEmpty, let raw = marked(on: page)?.value else { return nil }
        let visible = normalized(raw)
        guard !corrections.contains(visible) else { return nil }
        if edit.joinedEcho(on: page) != nil { return raw }
        // A complete, visibly reordered composition is a known result. A
        // prefix can still be arriving. Never replace an unrelated value.
        guard visible != spelling, visible.utf8.sorted() == spelling.utf8.sorted() else { return nil }
        return raw
    }

    func context(on page: TaskPage) -> TaskReply {
        var result: TaskReply = ["query": step.text, "committed": committed, "allowSuggestion": false,
                                 "alreadyTyped": true, "canRetype": false, "submitAfterCommit": step.submit]
        let keyboard = page.frame.inputKeyboard
        if awaitingClear { result["clearIssued"] = true }
        result["keyboardChoices"] = keyboard?.cells?.map(\.word) ?? keyboard?.choices.map(\.word)
        if let editor = marked(on: page) {
            result["markedText"] = editor.value
            if replacementValue(on: page) != nil {
                result["expectedSpelling"] = spelling
                if edit.joinedEcho(on: page) != nil { result["canCorrectSpelling"] = true }
            }
        }
        return result
    }

    /// If the thread names the intended word, resolve it on the keyboard.
    /// An app completion by that name may have moved during inference.
    func continuing(_ decision: TaskDecision, on page: TaskPage) -> TaskDecision {
        guard let first = decision.steps.first, marked(on: page) != nil else { return decision }
        switch first.kind {
        case .navigate, .choose, .point, .query:
            guard first.text == step.text else { return decision }
        case .select:
            guard page.frame.elements.contains(where: {
                page.frame.observation + ":" + $0.ref == first.text && $0.label == step.text && !$0.directInput
            }) else { return decision }
        default: return decision
        }
        let tail = decision.steps.dropFirst().drop { $0.kind == .query && $0.text == step.text }
        return TaskDecision(steps: [step] + tail, note: decision.note, outcome: decision.outcome,
                            replace: decision.replace == .insert ? .first : decision.replace, sources: decision.sources)
    }
}

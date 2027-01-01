import Foundation
import IPhoneUseRunnerSupport

extension TaskExecution {
    /// Select All operates on committed text. During composition it can leave
    /// the caret inside the spelling, so typing again would splice two runs.
    func clearSpelling(_ input: TaskPendingComposition, replacing before: String,
                       editor: TaskElement, on page: TaskPage) throws -> TaskPage {
        let cleared: TaskPage
        if let target = page.spellingClear(for: editor) {
            cleared = try tap(target, on: page)
        } else if page.frame.inputKeyboard?.numbered == true {
            // No visible clear control. Escape asks the active hardware IME
            // to cancel composition. Its release alone never implies empty.
            cleared = try send("press", ["key": "escape"], from: page)
            _ = consumeRelease(on: cleared)
        } else {
            throw TaskComposition.unconfirmed
        }
        trace[trace.count - 1]["progress"] = "spelling_clear"
        var clearing = input
        clearing.corrections.insert(input.normalized(before))
        clearing.awaitingClear = true
        controller?.composition = clearing
        return try resumeAfterClear(clearing, on: cleared)
    }

    func resumeAfterClear(_ input: TaskPendingComposition, on page: TaskPage) throws -> TaskPage {
        // The tap already returned an observation. A delayed update needs a
        // read, never another clear. Bind the new insert to the empty editor.
        if let editor = input.edit.clearedEditor(on: page) {
            return try correctSpelling(input, replacing: "", editor: editor, on: page)
        }
        let fresh = try refresh(page)
        guard let editor = input.edit.clearedEditor(on: fresh) else { throw TaskComposition.unconfirmed }
        return try correctSpelling(input, replacing: "", editor: editor, on: fresh)
    }
}

extension TaskPage {
    func spellingClear(for editor: TaskElement) -> TaskTarget? {
        // An AX Clear Text button can be nested inside a native search field.
        let clearLabels = ["clear text", "clear search", "清除文本", "清除文字", "清除搜索"]
        let buttons = frame.elements.filter {
            ["button", "unknown"].contains($0.role) && !$0.disabled && clearLabels.contains(TaskString.key($0.label))
                && abs($0.center.y - editor.center.y) <= 10
                && abs($0.center.x - editor.box.maxX) <= 30
                && frame.bounds.contains($0.box)
        }
        if let hit = try? TaskTarget.one(buttons.map({
            TaskTarget(point: $0.center, source: "ime_clear", label: $0.label)
        })) { return hit }

        // Custom toolbars may expose just an unlabeled button. Use only the
        // adjacent cross in this responder's image, never an app suggestion.
        guard let hint = frame.searchEcho ?? frame.searchHint, hint.responder?.ref == editor.ref,
              let box = hint.clear, let image = try? ScreenImage(png: png()),
              (try? TaskSearchAccessory.hasCross(image, box: box, screen: frame.screen)) == true else { return nil }
        let point = CGPoint(x: box.cgRect.midX, y: box.cgRect.midY)
        guard frame.bounds.contains(point) else { return nil }
        return TaskTarget(point: point, source: "ime_clear", label: "")
    }
}

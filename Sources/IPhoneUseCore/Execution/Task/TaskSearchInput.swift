import Foundation

extension TaskFrame {
    /// A composing keyboard can consume Space or drop a character when
    /// switching between letters, digits and symbols. Choose before dispatch.
    /// Never infer the layout from a locale, an app or a previous edit.
    func needsLiteralSearchPaste(_ text: String) -> Bool {
        guard text.utf8.allSatisfy({ (32...126).contains($0) }) else { return false }
        let categories = Set(text.utf8.map { byte -> Int in
            switch byte {
            case 65...90, 97...122: return 1
            case 48...57: return 2
            default: return 3
            }
        })
        guard categories.count > 1 || text.utf8.contains(32) else { return false }
        var grouped = Set<UInt8>()
        for key in elements where key.role == "key" && !key.disabled {
            let letters = key.label.lowercased().utf8.filter { $0 != 32 }
            guard (3...4).contains(letters.count), letters.allSatisfy({ (97...122).contains($0) }),
                  zip(letters, letters.dropFirst()).allSatisfy({ $1 == $0 + 1 }) else { continue }
            grouped.formUnion(letters)
        }
        return grouped.count >= 9
    }
}

/// Compare a released phrase with an editor that consumed its separators.
enum TaskSearchPhrase {
    static func words(_ text: String) -> Bool {
        guard text.utf8.count <= NativeKeyboard.maximumCharacters, text.contains(" "),
              !TaskTarget.sensitive(text) else { return false }
        return text.split(separator: " ", omittingEmptySubsequences: false).allSatisfy { word in
            !word.isEmpty && word.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) }
        }
    }

    static func joined(_ value: String, matches text: String) -> Bool {
        guard value.utf8.count < text.utf8.count, words(text) else { return false }
        var actual = value.utf8[...]
        for byte in text.utf8 {
            if actual.first == byte { actual = actual.dropFirst() } else if byte != 32 { return false }
        }
        return actual.isEmpty
    }
}

extension TaskExecution {
    func canRepairPhrase(_ step: TaskStep) -> Bool {
        guard let controller, controller.entry == .delegated, step.before == nil else { return false }
        let intent = controller.criteria
        return !intent.literalInput && intent.scopeTitle == nil && intent.scopeType == nil
            && intent.searchScopes.isEmpty && TaskSearchPhrase.words(step.text)
    }

    func preferSearchKeys(_ step: TaskStep, field: TaskElement, on page: TaskPage) -> Bool {
        guard canRepairPhrase(step),
              field.focused, field.role == "search_field", field.identity != nil,
              field.state == "empty", field.value == "" else { return false }
        // A native search editor identifies its purpose even when the
        // submit key is hidden or disabled until something is entered.
        let bottom = page.frame.elements.filter { $0.role == "key" }.map(\.box.minY).min() ?? 0
        return page.frame.elements.contains {
            ["cell", "row", "list_item", "table_row"].contains($0.role)
                && !$0.disabled && !$0.changesState && $0.box.minY > field.box.maxY
                && $0.box.maxY < bottom && page.frame.bounds.contains($0.center)
        }
    }
}

extension TaskPage {
    func phraseSuggestion(_ text: String, editor: TaskElement) -> TaskTarget? {
        guard !frame.interrupted else { return nil }
        let key = TaskString.key(text)
        let bottom = frame.elements.filter { $0.role == "key" }.map(\.box.minY).min() ?? frame.bounds.maxY
        let rows = frame.elements.filter {
            $0.representsRow && TaskString.key($0.label) == key && $0.box.minY > editor.box.maxY
                && $0.box.maxY < bottom && frame.bounds.contains($0.center)
        }
        // The row is independently actionable. Only its named search
        // glyph and matching title may disambiguate it from a result.
        return try? TaskTarget.one(rows.compactMap { row in
            guard !row.changesState, !row.disabled, let caption = row.searchCaption,
                  !sponsored(row.box) else { return nil }
            let point = CGPoint(x: caption.title.cgRect.midX, y: caption.title.cgRect.midY)
            guard row.box.contains(point), clear(point) else { return nil }
            return TaskTarget(point: point, source: "confirmed_suggestion", label: row.label)
        })
    }
}

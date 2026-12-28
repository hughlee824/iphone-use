import Foundation

/// Keystrokes are private to a single query. The route, completion
/// proof and user-visible answer always refer to the requested literal text.
enum TaskSearchKeys: Equatable {
    case marked(String)
    case literal(String)
    case latin(String)

    var keys: String {
        switch self {
        case .marked(let keys), .literal(let keys), .latin(let keys): return keys
        }
    }

    static func plan(_ text: String, keyboard: SystemKeyboard?) -> Self? {
        guard let keyboard, keyboard.pinyin, keyboard.choices.isEmpty else { return nil }
        if let syllables = transcription(text) { return .marked(syllables) }
        // Space would choose the highlighted conversion, which can be a
        // different word. Resolve a single run from the actual IME strip.
        if singleWord(text) { return .literal(text) }
        guard let keys = latinKeys(text),
              keys.utf8.count <= NativeKeyboard.maximumCharacters else { return nil }
        return .latin(keys)
    }

    static func singleWord(_ text: String) -> Bool {
        (1...NativeKeyboard.maximumCharacters).contains(text.utf8.count) &&
            text.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) }
    }

    /// Repair only the word boundaries the editor actually consumed.
    /// One Space commits that run, the other inserts the missing space.
    static func repair(_ text: String, joined: String) -> String {
        var result = ""
        var visible = joined[...]
        for character in text {
            if character == " ", visible.first != " " {
                result.append(" ")
            } else if !visible.isEmpty {
                visible.removeFirst()
            }
            result.append(character)
        }
        return result.utf8.count <= NativeKeyboard.maximumCharacters ? result : text
    }

    /// Word-level transcription keeps polyphonic readings in context. The
    /// local tokenizer never sends user text to a separate language service.
    static func transcription(_ text: String) -> String? {
        guard text.utf16.count <= 24, let words = KeyboardSpelling.words(text) else { return nil }
        let result = words.map(\.keys).joined()
        guard result.utf8.count <= NativeKeyboard.maximumCharacters else { return nil }
        return result
    }

    /// The extra separators in a compound run belong to the input method.
    /// No app-level submission decision is made while generating text.
    private static func latinKeys(_ text: String) -> String? {
        guard let first = text.utf8.first, (65...90).contains(first) else { return nil }
        let parts = text.split(separator: " ", omittingEmptySubsequences: false)
        if parts.count > 1, parts.allSatisfy({ word in
            guard let head = word.utf8.first, (65...90).contains(head) else { return false }
            return word.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) }
        }) {
            return parts.joined(separator: "  ") + " "
        }
        let stem = text.prefix(while: { !$0.isNumber })
        let digits = text.dropFirst(stem.count)
        let groups = digits.split(separator: "-", omittingEmptySubsequences: false)
        guard !digits.isEmpty, groups.allSatisfy({ group in
            !group.isEmpty && group.utf8.allSatisfy { (48...57).contains($0) }
        }), stem.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || $0 == 45 })
        else { return nil }
        return String(stem) + " " + digits
    }
}

extension TaskSearchKeys {
    var composition: String? {
        switch self {
        case .marked(let keys), .literal(let keys): return keys
        case .latin: return nil
        }
    }

    var progress: String {
        switch self {
        case .marked: return "pinyin_composition"
        case .latin, .literal: return "latin_composition"
        }
    }
}

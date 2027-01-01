import Foundation

/// Keystrokes are private to a single query. The route, completion
/// proof and user-visible answer always refer to the requested literal text.
enum TaskSearchKeys: Equatable {
    case marked(String)
    case literal(String)

    var keys: String {
        switch self {
        case .marked(let keys), .literal(let keys): return keys
        }
    }

    static func pending(_ text: String, keyboard: SystemKeyboard?) -> Self? {
        guard let keyboard, keyboard.pinyin, keyboard.choices.isEmpty else { return nil }
        if let syllables = transcription(text) { return .marked(syllables) }
        // Space would choose the highlighted conversion, which can be a
        // different word. Resolve a single run from the actual IME strip.
        if singleWord(text) { return .literal(text) }
        // A mixed edit cannot be resumed as one unconfirmed spelling.
        return nil
    }

    static func singleWord(_ text: String) -> Bool {
        (1...NativeKeyboard.compositionSegment).contains(text.utf8.count) &&
            text.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) }
    }

    /// Word-level transcription keeps polyphonic readings in context. The
    /// local tokenizer never sends user text to a separate language service.
    static func transcription(_ text: String) -> String? {
        guard text.utf16.count <= 24, let words = KeyboardSpelling.words(text) else { return nil }
        let result = words.map(\.keys).joined()
        guard result.utf8.count <= NativeKeyboard.compositionSegment else { return nil }
        return result
    }

    var progress: String {
        switch self {
        case .marked: return "pinyin_composition"
        case .literal: return "latin_composition"
        }
    }
}

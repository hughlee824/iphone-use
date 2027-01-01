import Foundation

/// Match an app suggestion for result classification only.
enum TaskSearchPhrase {
    static func words(_ text: String) -> Bool {
        guard text.utf8.count <= NativeKeyboard.compositionSegment, text.contains(" ") else { return false }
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

import Foundation

/// A failed candidate search may leave only a prefix of the sent spelling.
/// Describe the interruption without retaining or logging any editor text.
extension KeyboardTextPlan {
    func clipping(completed: Int, requested: String?, mode: String,
                  original: String?, observed: String?) -> [String: Int]? {
        guard let observed, !observed.isEmpty, observed != original else { return nil }
        var count = 0
        var prefix = ""
        for piece in pieces {
            if case .source = piece { continue }
            if count == completed {
                guard let spelling = piece.spelling, spelling.count > 1 else { return nil }
                let committed = requested.map { String($0.prefix(prefix.count)) } ?? prefix
                let expected = mode == "append" ? (original ?? "") + committed : committed
                guard let retained = Self.partialLetters(in: observed, after: expected, spelling: spelling,
                                                         anchored: mode == "replace" || original == ""
                                                             || (mode == "append" && original != nil))
                else { return nil }
                let length = requested?.count ?? pieces.reduce(0) { $0 + $1.committed.count }
                return ["committedCharacters": committed.count, "remainingCharacters": length - committed.count,
                        "retainedLetters": retained, "spellingLetters": spelling.count]
            }
            prefix += piece.committed
            count += 1
        }
        return nil
    }

    private static func partialLetters(in value: String, after prefix: String, spelling: String,
                                       anchored: Bool) -> Int? {
        // Ignore IME spacing in the marked suffix only. Do not fold ordinary
        // spaces, punctuation or any characters from the committed prefix.
        var body = value[...]
        var letters = ""
        var match: Int?
        while let last = body.popLast() {
            if last.isASCII && last.isLetter {
                letters.insert(last, at: letters.startIndex)
            } else if last.isASCII || !last.isWhitespace {
                break
            }
            if letters == spelling { return nil }
            if letters.count >= spelling.count { break }
            if !letters.isEmpty, anchored ? body == prefix : body.hasSuffix(prefix),
               spelling.hasPrefix(letters) { match = letters.count }
        }
        return match
    }
}

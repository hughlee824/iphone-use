import Foundation

/// A nearby character counter can suggest a transport. It never supplies a
/// maximum accepted request size and never changes the requested text.
struct TextInputSpace {
    private struct Counter: Hashable {
        let used: Int
        let limit: Int
        let utf16: Bool

        private static let format = try? NSRegularExpression(
            pattern: #"^\s*(\d{1,7})\s*(?:/|\bof\b)\s*(\d{1,7})\s*(utf-?16|characters?|字|字符)?\s*$"#)

        init?(_ label: String) {
            let text = label.folding(options: .widthInsensitive, locale: nil).lowercased() as NSString
            let range = NSRange(location: 0, length: text.length)
            guard let match = Self.format?.firstMatch(in: text as String, range: range),
                  let count = Int(text.substring(with: match.range(at: 1))),
                  let maximum = Int(text.substring(with: match.range(at: 2))),
                  maximum > 0, count <= maximum else { return nil }
            used = count
            limit = maximum
            utf16 = text.contains("utf")
        }

        func count(_ text: String) -> Int { utf16 ? text.utf16.count : text.count }
    }

    private let counter: Counter
    private let selected: Int

    init?(labels: [String], original: String?, selection: Range<Int>? = nil) {
        let matches = Set(labels.compactMap(Counter.init).filter { counter in
            original.map { counter.count($0) == counter.used } ?? true
        })
        guard matches.count == 1, let match = matches.first else { return nil }
        counter = match
        if let original, let selection, selection.lowerBound >= 0, selection.upperBound <= original.utf16.count,
           let range = Range(NSRange(selection), in: original),
           range.lowerBound.samePosition(in: original) != nil, range.upperBound.samePosition(in: original) != nil {
            selected = match.count(String(original[range]))
        } else {
            selected = 0
        }
    }

    func remaining(mode: String) -> Int {
        let retained = mode == "replace" ? 0 : counter.used - (mode == "insert" ? selected : 0)
        return counter.limit - retained
    }

    func count(_ text: String) -> Int { counter.count(text) }
}

extension KeyboardTextPlan.Piece {
    var committed: String {
        switch self {
        case .keys(let text), .literal(let text): return text
        case .convert(let word): return word.text
        case .lineBreak: return "\n"
        case .source: return ""
        }
    }

    var spelling: String? {
        switch self {
        case .convert(let word): return word.keys
        case .literal(let text): return text
        default: return nil
        }
    }
}

extension KeyboardTextPlan {
    func prefersWholeEdit(space: TextInputSpace?, mode: String, priorClipping: Bool) -> Bool {
        guard let space else { return priorClipping && pieces.contains { $0.spelling != nil } }
        var available = space.remaining(mode: mode)
        for piece in pieces {
            if let letters = piece.spelling {
                // The IME may render a narrow space between syllables, even
                // though the hardware sends only the spelling letters.
                var width = letters.count
                if case .convert(let word) = piece { width += KeyboardRoute.syllables(for: word.text) - 1 }
                if priorClipping || width > available { return true }
            }
            available -= space.count(piece.committed)
        }
        return false
    }
}

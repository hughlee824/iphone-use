import Foundation

/// A complete keyboard route is chosen before the first editing shortcut.
/// Unsupported text keeps the original native input method.
struct KeyboardTextPlan {
    enum Piece: Equatable {
        case convert(KeyboardSpelling.Word)
        case literal(String)
        case keys(String)
        case lineBreak
    }

    let pieces: [Piece]
    private init(pieces: [Piece]) { self.pieces = pieces }
    private static let punctuation: [UnicodeScalar: UnicodeScalar] = [
        "，": ",", "。": ".", "？": "?", "！": "!", "：": ":", "；": ";", "（": "(", "）": ")", "、": "\\"
    ]

    init?(_ text: String, layout: SystemKeyboard.Layout) {
        var output = [Piece]()
        var tail = text.unicodeScalars[...]
        while let scalar = tail.first {
            if KeyboardSpelling.isHan(scalar) {
                let run = tail.prefix(while: KeyboardSpelling.isHan)
                guard layout.pinyin, let words = KeyboardSpelling.words(String(run)) else { return nil }
                output.append(contentsOf: words.map(Piece.convert))
                tail = tail[run.endIndex...]
            } else if Self.isLetter(scalar), layout.pinyin {
                let word = tail.prefix(while: Self.isLetter)
                guard word.count <= NativeKeyboard.maximumCharacters else { return nil }
                output.append(.literal(String(word)))
                tail = tail[word.endIndex...]
            } else if scalar == "\n" {
                guard layout.lineBreak else { return nil }
                output.append(.lineBreak)
                tail = tail.dropFirst()
            } else {
                let literal = Self.keys(from: &tail, layout: layout)
                guard !literal.isEmpty else { return nil }
                output.append(.keys(literal))
            }
        }
        guard !output.isEmpty else { return nil }
        pieces = output
    }

    private static func keys(from tail: inout Substring.UnicodeScalarView, layout: SystemKeyboard.Layout) -> String {
        var literal = ""
        while let next = tail.first, literal.utf8.count < NativeKeyboard.maximumCharacters {
            if layout.pinyin && Self.isLetter(next) { break }
            if (32...126).contains(next.value) {
                literal.unicodeScalars.append(next)
            } else if layout.pinyin, let key = punctuation[next] {
                literal.unicodeScalars.append(key)
            } else {
                break
            }
            tail = tail.dropFirst()
        }
        return literal
    }

    private static func isLetter(_ scalar: UnicodeScalar) -> Bool {
        (65...90).contains(scalar.value) || (97...122).contains(scalar.value)
    }
}

extension KeyboardTextPlan {
    // Keep the original word boundaries. If the existing selection already
    // spans the entire difference, no selection gesture or re-tokenizing is needed.
    func edit(in original: String, selection: Range<Int>, requested: String) -> Self? {
        guard selection.lowerBound >= 0, selection.upperBound <= original.utf16.count,
              let range = Range(NSRange(location: selection.lowerBound, length: selection.count), in: original)
        else { return nil }
        let prefix = original[..<range.lowerBound], suffix = original[range.upperBound...]
        let start = prefix.utf16.count, end = requested.utf16.count - suffix.utf16.count
        guard start == selection.lowerBound, suffix.utf16.count == original.utf16.count - selection.upperBound,
              start < end, !prefix.isEmpty || !suffix.isEmpty,
              requested.utf8.starts(with: prefix.utf8),
              requested.utf8.suffix(suffix.utf8.count).elementsEqual(suffix.utf8) else { return nil }
        var offset = 0
        var changed: [Piece] = []
        for piece in pieces {
            let next = offset + piece.sourceLength
            if next > start && offset < end {
                guard offset >= start, next <= end else { return nil }
                changed.append(piece)
            }
            offset = next
        }
        guard offset == requested.utf16.count, !changed.isEmpty else { return nil }
        return Self(pieces: changed)
    }
}

private extension KeyboardTextPlan.Piece {
    var sourceLength: Int {
        switch self {
        case .convert(let word): return word.text.utf16.count
        // Each mapped punctuation mark occupies a single UTF-16 unit.
        case .literal(let text), .keys(let text): return text.utf16.count
        case .lineBreak: return 1
        }
    }
}

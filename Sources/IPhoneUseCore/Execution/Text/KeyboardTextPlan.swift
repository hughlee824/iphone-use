import Foundation

/// A complete keyboard route is chosen before the first editing shortcut.
/// Unsupported text keeps the original native input method.
struct KeyboardTextPlan {
    enum Piece: Equatable {
        case source(KeyboardSource)
        case convert(KeyboardSpelling.Word)
        case literal(String)
        case keys(String)
        case lineBreak
    }

    let pieces: [Piece]
    private static let punctuation: [UnicodeScalar: UnicodeScalar] = [
        "，": ",", "。": ".", "？": "?", "！": "!", "：": ":", "；": ";", "（": "(", "）": ")", "、": "\\",
        "｜": "|", "～": "~"
    ]

    init(pieces: [Piece]) {
        self.pieces = pieces
    }

    static func supportsPunctuation(_ scalar: UnicodeScalar) -> Bool { punctuation[scalar] != nil }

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
                guard word.count <= NativeKeyboard.compositionSegment else { return nil }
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
        while let next = tail.first, literal.utf8.count < NativeKeyboard.compositionSegment {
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

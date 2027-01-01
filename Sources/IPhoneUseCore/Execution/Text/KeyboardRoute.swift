import Foundation

/// Build the whole route before the first editing shortcut. Unsupported text
/// falls back as one unit, so an unsupported suffix never duplicates a prefix.
struct KeyboardRoute {
    private enum Kind { case ascii, phonetic, symbol }
    private let inventory: KeyboardInventory
    private let pinyin: SystemKeyboard.Layout
    private let latin: SystemKeyboard.Layout

    init(_ inventory: KeyboardInventory) {
        self.inventory = inventory
        pinyin = SystemKeyboard.Layout(pinyin: true, lineBreak: inventory.multiline)
        latin = SystemKeyboard.Layout(pinyin: false, lineBreak: inventory.multiline)
    }

    func make(_ text: String) -> KeyboardTextPlan? {
        guard inventory.entry.encodesKeys else { return nil }
        var result = Builder(current: inventory.entry)
        var tail = text[...]
        while let initial = tail.first {
            guard let kind = kind(of: initial) else { return nil }
            let span = kind == .symbol ? tail.prefix(1) : tail.prefix { self.kind(of: $0) == kind }
            switch kind {
            case .ascii:
                guard ascii(span, to: &result) else { return nil }
            case .phonetic:
                guard phonetic(span, to: &result) else { return nil }
            case .symbol:
                guard symbol(initial, to: &result) else { return nil }
            }
            tail = tail[span.endIndex...]
        }
        return result.pieces.isEmpty ? nil : KeyboardTextPlan(pieces: result.pieces)
    }

    private func kind(of character: Character) -> Kind? {
        guard character.unicodeScalars.count == 1, let first = character.unicodeScalars.first else { return nil }
        if (32...126).contains(first.value) || (inventory.multiline && first == "\n") { return .ascii }
        guard inventory.available.contains(.pinyin) else { return nil }
        if KeyboardSpelling.isHan(first) || KeyboardTextPlan.supportsPunctuation(first) { return .phonetic }
        return Self.keywords[character] == nil ? nil : .symbol
    }

    private func ascii(_ text: Substring, to result: inout Builder) -> Bool {
        if text.utf8.allSatisfy({ (48...57).contains($0) || $0 == 32 || $0 == 10 }) {
            return result.append(text, on: result.current, using: latin)
        }
        let hasLatin = inventory.available.contains(.latin)
        if result.current == .pinyin {
            let plain = text.prefix { $0.isLetter || $0.isNumber || $0 == " " || $0 == "\n" }
            if plain == text, text.contains(" ") || !hasLatin,
               result.append(text, on: .pinyin, using: pinyin) { return true }
            // A switcher can consume a following space. Keep the complete
            // preceding words with the current IME, switch for ASCII symbols.
            if hasLatin, plain != text, let space = plain.lastIndex(of: " "),
               result.append(text[...space], on: .pinyin, using: pinyin) {
                return result.append(text[text.index(after: space)...], on: .latin, using: latin)
            }
        }
        return hasLatin && result.append(text, on: .latin, using: latin)
    }

    private func phonetic(_ text: Substring, to result: inout Builder) -> Bool {
        if result.append(text, on: .pinyin, using: pinyin) { return true }
        // Some tokenizers cannot transcribe consecutive number ideographs.
        // Keep the longest transcribable word, splitting only where necessary.
        var tail = text
        while !tail.isEmpty {
            var end = tail.prefix(NativeKeyboard.compositionSegment).endIndex
            while end > tail.startIndex && !result.append(tail[..<end], on: .pinyin, using: pinyin) {
                end = tail.index(before: end)
            }
            guard end != tail.startIndex else { return false }
            tail = tail[end...]
        }
        return true
    }

    /// IME keywords are spelling hints. Only the exact system candidate
    /// supplies a shortcut or touch. Composite emoji take the Unicode route.
    private static let keywords: [Character: String] = [
        "🙂": "呵呵", "😊": "微笑", "😀": "嘿嘿", "😂": "笑哭", "😍": "花痴", "😭": "大哭",
        "🍓": "草莓", "🍰": "蛋糕", "🍎": "苹果", "🍌": "香蕉", "🍉": "西瓜", "🍵": "茶",
        "🐱": "猫", "🐶": "狗", "🐼": "熊猫", "🐰": "兔子", "🌹": "玫瑰", "🌸": "樱花",
        "🚀": "火箭", "🌙": "月亮", "🌈": "彩虹", "🌍": "地球", "💡": "灯泡", "🎂": "生日蛋糕"
    ]

    static func syllables(for text: String) -> Int {
        if text.count == 1, let character = text.first, let keyword = keywords[character] { return keyword.count }
        return text.count
    }

    private func symbol(_ character: Character, to result: inout Builder) -> Bool {
        guard let keyword = Self.keywords[character], let words = KeyboardSpelling.words(keyword) else { return false }
        let spelling = words.map(\.keys).joined()
        result.change(to: .pinyin)
        result.pieces.append(.convert(.init(text: String(character), keys: spelling)))
        return true
    }

    private struct Builder {
        var current: KeyboardSource
        var pieces: [KeyboardTextPlan.Piece] = []

        mutating func change(to source: KeyboardSource) {
            if current != source || pieces.isEmpty { pieces.append(.source(source)) }
            current = source
        }

        mutating func append(_ span: Substring, on source: KeyboardSource,
                             using layout: SystemKeyboard.Layout) -> Bool {
            guard let part = KeyboardTextPlan(String(span), layout: layout) else { return false }
            change(to: source)
            pieces += part.pieces
            return true
        }
    }
}

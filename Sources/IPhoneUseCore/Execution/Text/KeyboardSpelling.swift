import Foundation
import CoreFoundation

/// Transcribe locally, keeping polyphonic readings in their word context.
enum KeyboardSpelling {
    struct Word: Equatable {
        let text: String
        let keys: String
    }

    static func isHan(_ scalar: UnicodeScalar) -> Bool {
        (0x3400...0x4dbf).contains(scalar.value) || (0x4e00...0x9fff).contains(scalar.value)
    }

    static func words(_ text: String) -> [Word]? {
        guard !text.isEmpty, text.unicodeScalars.allSatisfy(isHan) else { return nil }
        let range = CFRangeMake(0, text.utf16.count)
        guard let tokenizer = CFStringTokenizerCreate(nil, text as CFString, range, kCFStringTokenizerUnitWord,
                                                      Locale(identifier: "zh_CN") as CFLocale) else { return nil }
        let source = text as NSString
        var end = 0
        var result = [Word]()
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let span = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let attribute = kCFStringTokenizerAttributeLatinTranscription
            guard span.location == end, span.length > 0,
                  let word = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, attribute) as? String,
                  !word.isEmpty else { return nil }
            let keys = word.decomposedStringWithCanonicalMapping
                .replacingOccurrences(of: "u\u{308}", with: "v")
                .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            guard keys.utf8.allSatisfy({ (97...122).contains($0) }),
                  keys.utf8.count <= NativeKeyboard.compositionSegment else { return nil }
            let original = source.substring(with: NSRange(location: span.location, length: span.length))
            // A number on its own competes with digits and keycap emoji in the
            // candidate strip. Keep a single-character unit in the same spelling
            // when the tokenizer split them. Prefix selection still works.
            if let last = result.last, last.text.count == 1, last.text.first?.isNumber == true,
               original.count == 1, original.first?.isNumber == false {
                result[result.count - 1] = Word(text: last.text + original, keys: last.keys + keys)
            } else {
                result.append(Word(text: original, keys: keys))
            }
            end += span.length
        }
        return end == range.length ? result : nil
    }
}

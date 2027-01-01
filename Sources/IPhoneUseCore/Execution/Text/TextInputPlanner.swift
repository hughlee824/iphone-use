import Foundation

/// Capabilities belong to the active keyboard, not the app or the host locale.
/// A source with no encoder is still a valid destination for restoration.
enum KeyboardSource: Equatable, Hashable {
    case latin, pinyin, emoji, other(String), unknown

    var encodesKeys: Bool { self == .latin || self == .pinyin }
}

struct KeyboardInventory {
    let current: KeyboardSource
    let available: Set<KeyboardSource>
    let multiline: Bool

    var entry: KeyboardSource {
        if current.encodesKeys { return current }
        if available.contains(.latin) { return .latin }
        return available.contains(.pinyin) ? .pinyin : current
    }
}

/// An extension can offer a single real editor insertion for a mode it supports.
/// Empty capability means there is no installed or connected provider. Once a
/// delivery starts its result is authoritative, including an uncertain failure.
protocol NativeTextInsertion {
    func supports(mode: String) -> Bool
    func insert(_ text: String, mode: String, checkHealth: () throws -> Void) throws -> [String: Any]
}

struct TextInputPlanner {
    enum Route {
        case keyboard(KeyboardTextPlan)
        case extensionInsert
        case retype(Retype)
        case paste

        var firstSource: KeyboardSource? {
            switch self {
            case .keyboard(let plan):
                if case .source(let first) = plan.pieces.first { return first }
                return nil
            case .retype(let anchor): return anchor.source
            default: return nil
            }
        }
    }

    /// AX ranges use UTF-16. Only a standalone, literally reproducible character
    /// is eligible. Never borrow a scalar from a grapheme or add a sentinel.
    struct Retype: Equatable {
        let range: NSRange
        let character: Character
        let source: KeyboardSource
        let moveToEnd: Bool
    }

    let text: String
    let mode: String
    let canInsert: Bool
    let canSetValue: Bool
    var space: TextInputSpace?
    var priorClipping = false

    func plan(_ inventory: KeyboardInventory) -> Route {
        if let plan = KeyboardRoute(inventory).make(text) {
            if plan.prefersWholeEdit(space: space, mode: mode, priorClipping: priorClipping) {
                return canInsert ? .extensionInsert : .paste
            }
            return .keyboard(plan)
        }
        if canInsert { return .extensionInsert }
        if canSetValue, mode == "replace", space == nil, let match = anchor(inventory) { return .retype(match) }
        return .paste
    }

    private func anchor(_ inventory: KeyboardInventory) -> Retype? {
        guard inventory.entry.encodesKeys else { return nil }
        var best: Retype?
        var priority = Int.max
        var offset = text.utf16.count
        for character in text.reversed() {
            offset -= character.utf16.count
            guard character.utf8.count == 1, let byte = character.asciiValue else { continue }
            let rank: Int
            switch byte {
            case 48...57: rank = 0
            case 32: rank = 1
            case 33...126 where inventory.available.contains(.latin): rank = 2
            case 10 where inventory.multiline: rank = 3
            default: continue
            }
            if rank < priority {
                priority = rank
                best = Retype(range: NSRange(location: offset, length: 1), character: character,
                              source: rank == 2 ? .latin : inventory.entry, moveToEnd: offset + 1 < text.utf16.count)
                if rank == 0 { break }
            }
        }
        return best
    }
}

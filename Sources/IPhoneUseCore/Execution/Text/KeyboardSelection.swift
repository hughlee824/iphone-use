import Foundation
import IPhoneUseRunnerSupport

/// Only the system candidate strip may complete a spelling. An app's search
/// suggestions and rows never provide keyboard coordinates or shortcuts.
struct KeyboardSelection {
    enum Action {
        case key(String)
        case touch(ScreenRect)
    }

    let action: Action
    let word: String

    init?(_ remaining: Substring, literal: Bool, keyboard: SystemKeyboard) {
        let key = keyboard.prefix(of: remaining)
        if let key, key.word == remaining {
            action = .key(key.key)
            word = key.word
        } else if let cell = keyboard.cells?.first(where: { $0.word == remaining }) {
            action = .touch(cell.rect)
            word = cell.word
        } else if !literal, let key {
            action = .key(key.key)
            word = key.word
        } else if !literal, let cell = keyboard.cells?.filter({
            !$0.word.isEmpty && remaining.hasPrefix($0.word)
        }).max(by: { $0.word.count < $1.word.count }) {
            action = .touch(cell.rect)
            word = cell.word
        } else {
            return nil
        }
    }
}

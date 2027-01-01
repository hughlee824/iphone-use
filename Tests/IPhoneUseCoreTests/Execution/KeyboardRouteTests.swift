import XCTest
@testable import IPhoneUseCore

final class KeyboardRouteTests: XCTestCase {
    func testRoutesKeepTheInputIntactAcrossScriptAndKeyboardBoundaries() throws {
        let fragments = ["River", " A  B ", "ABC-09", "val_27", "风", "春天", "42", "\n", "🍓", "🍰"]
        for start in [KeyboardSource.latin, .pinyin] {
            let inventory = KeyboardInventory(current: start, available: [.pinyin, .latin], multiline: true)
            for left in fragments {
                for right in fragments {
                    let goal = left + right
                    let request = TextInputPlanner(text: goal, mode: "insert", canInsert: true, canSetValue: true)
                    guard case .keyboard(let plan) = request.plan(inventory) else { return XCTFail(goal) }
                    var active: KeyboardSource?
                    var result = ""
                    for piece in plan.pieces {
                        switch piece {
                        case .source(let next):
                            XCTAssertNotEqual(active, next)
                            active = next
                        case .keys(let text):
                            XCTAssertNotNil(active)
                            XCTAssertFalse(try NativeKeyboard.keys(for: text, mode: "insert").isEmpty)
                            result += text
                        case .convert(let word):
                            XCTAssertEqual(active, .pinyin)
                            result += word.text
                        case .literal(let literal):
                            XCTAssertEqual(active, .pinyin)
                            result += literal
                        case .lineBreak: result += "\n"
                        }
                    }
                    XCTAssertEqual(Array(result.utf8), Array(goal.utf8))
                }
            }
        }
    }

    func testFullRequestSelectsOneRouteWithOrWithoutAnEncoder() {
        let layouts: [Set<KeyboardSource>] = [[], [.pinyin], [.latin], [.other("French"), .emoji], [.pinyin, .latin]]
        for available in layouts {
            let inventory = KeyboardInventory(current: .unknown, available: available, multiline: false)
            for text in ["A7🍋‍🟩", "👨🏻‍🍳한국어", "Русский 7", "👨‍👧‍👦", "初めまして"] {
                for mode in ["insert", "append", "replace"] {
                    for provider in [true, false] {
                        let request = TextInputPlanner(text: text, mode: mode, canInsert: provider, canSetValue: true)
                        switch request.plan(inventory) {
                        case .extensionInsert: XCTAssertTrue(provider)
                        case .paste: XCTAssertFalse(provider)
                        case .retype(let anchor):
                            XCTAssertFalse(provider)
                            XCTAssertEqual(mode, "replace")
                            XCTAssertTrue(available.contains(anchor.source))
                            XCTAssertEqual((text as NSString).substring(with: anchor.range), "7")
                        case .keyboard: XCTFail("Unsupported suffix must not leave a partial edit")
                        }
                    }
                }
            }
        }
    }
}

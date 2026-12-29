import XCTest
@testable import IPhoneUseCore

final class NativeTextInputTests: XCTestCase {
    func testAutoPrefersKeyboardBeforeStagingText() throws {
        let layout = SystemKeyboard.Layout(keys: ["选拼音", "换行"], role: "text_view")
        for text in ["南风", "Code 302", "B8南京2", "A\n第二行。"] {
            for mode in ["insert", "append", "replace"] {
                let fallback = try NativeTextInput(text: text, mode: mode)
                let plan = try XCTUnwrap(fallback.keyboardPlan(for: text, method: nil) { layout })
                XCTAssertFalse(NativeTextInput.composition(plan).usesPasteboard)
                XCTAssertNotNil(fallback.keyboardPlan(for: text, method: "auto") { layout })
            }
        }
        let emoji = "箱子 🧳"
        let fallback = try NativeTextInput(text: emoji, mode: "insert")
        XCTAssertNil(fallback.keyboardPlan(for: emoji, method: "auto") { layout })
        XCTAssertTrue(fallback.usesPasteboard)
    }

    func testExplicitMethodsAndClearDoNotEvenProbeTheLayout() throws {
        for (method, text) in [("paste", "海边\nCloud7"), ("keys", "House1"), ("auto", "")] {
            let input = try NativeTextInput(text: text, mode: "replace", method: method)
            XCTAssertNil(input.keyboardPlan(for: text, method: method) {
                XCTFail("An explicit method or clear should not inspect candidates")
                return .init(keys: ["拼音", "换行"], role: "text_view")
            })
            XCTAssertEqual(input.usesPasteboard, method == "paste")
        }
    }
}

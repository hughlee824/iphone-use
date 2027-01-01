import XCTest
import AppleNativeBridge
@testable import IPhoneUseCore

final class NativeTextInputTests: XCTestCase {
    private let both = KeyboardInventory(current: .pinyin, available: [.pinyin, .latin], multiline: true)

    func testAutoPrefersKeyboardBeforeStagingText() throws {
        for text in ["南风", "Code 302", "B8南京2", "A\n第二行。", "草莓🍓", "云A-2\n南京"] {
            for mode in ["insert", "append", "replace"] {
                let input = TextInputPlanner(text: text, mode: mode, canInsert: true, canSetValue: true)
                guard case .keyboard(let plan) = input.plan(both) else { return XCTFail(text) }
                XCTAssertFalse(NativeTextInput.composition(plan).usesPasteboard)
                XCTAssertTrue(NativeTextInput.automatic(["text": text]))
                XCTAssertTrue(NativeTextInput.automatic(["text": text, "textMethod": "auto"]))
            }
        }
        let text = "箱子 🧳"
        let fallback = try NativeTextInput(text: text, mode: "insert")
        XCTAssertTrue(fallback.usesPasteboard)
        let input = TextInputPlanner(text: text, mode: "insert", canInsert: false, canSetValue: true)
        guard case .paste = input.plan(both) else { return XCTFail("Insert must not replace existing text") }
    }

    func testExplicitMethodsAndClearDoNotEvenProbeTheLayout() throws {
        for (method, text) in [("paste", "海边\nCloud7"), ("keys", "House1"), ("auto", "")] {
            let input = try NativeTextInput(text: text, mode: "replace", method: method)
            XCTAssertFalse(NativeTextInput.automatic(["text": text, "textMethod": method]))
            XCTAssertEqual(input.usesPasteboard, method == "paste")
        }
    }

    func testNoSplicingGraphemesOrUnconfirmedReturn() {
        let single = KeyboardInventory(current: .latin, available: [.latin], multiline: false)
        for text in ["👨‍👧", "🧑🏿‍🚒", "1️⃣", "🇪🇸", "↔️", "e\u{301}", "\r\n", "한글\n", "かな", "海"] {
            let input = TextInputPlanner(text: text, mode: "replace", canInsert: false, canSetValue: true)
            guard case .paste = input.plan(single) else { return XCTFail(text) }
        }
        let combined = TextInputPlanner(text: "👨‍👧\r\n9️⃣", mode: "replace", canInsert: false, canSetValue: true)
        guard case .paste = combined.plan(both) else { return XCTFail("CRLF is not an independent linefeed") }
    }

    func testUSBRetypeUsesRightmostBestStandaloneCharacterAndPreservesEditorMode() throws {
        for (text, key) in [("🚵‍♀️台 3가5! ", "5"), ("한국 A", " "), ("👨‍👧\n", "\n"), ("かなB", "B")] {
            for mode in ["insert", "append", "replace"] {
                let input = TextInputPlanner(text: text, mode: mode, canInsert: false, canSetValue: true)
                switch input.plan(both) {
                case .retype(let anchor):
                    XCTAssertEqual(mode, "replace")
                    XCTAssertEqual((text as NSString).substring(with: anchor.range), key)
                    XCTAssertEqual(anchor.range, (text as NSString).range(of: key, options: .backwards))
                    XCTAssertEqual(anchor.moveToEnd, !text.hasSuffix(key))
                case .paste: XCTAssertNotEqual(mode, "replace")
                default: XCTFail(text)
                }
            }
        }
    }

    func testOptionalInsertionTakesPrecedenceOverReplacementAndPaste() {
        let alternate = KeyboardInventory(current: .other("Other"), available: [.other("Other")], multiline: true)
        for layouts in [both, alternate] {
            for text in ["ภาษาไทย", "λόγος 1", "👩🏽‍💻"] {
                let input = TextInputPlanner(text: text, mode: "replace", canInsert: true, canSetValue: true)
                guard case .extensionInsert = input.plan(layouts) else { return XCTFail(text) }
            }
        }
    }

    func testOnlyPreDispatchUnavailabilityCanFallBackToPaste() throws {
        XCTAssertFalse(try NativeTextReplacement.selected(.unavailable))
        XCTAssertTrue(try NativeTextReplacement.selected(.selectionSent))
        for state in [ASAXEditState.attempted, .valueSent] {
            XCTAssertThrowsError(try NativeTextReplacement.selected(state)) { error in
                let failure = error as? ActionFailure
                XCTAssertEqual(failure?.possiblyExecuted, true)
                XCTAssertEqual(failure?.result?["writeUncertain"] as? Bool, true)
                XCTAssertEqual(failure?.result?["axValueSent"] as? Bool, state == .valueSent)
            }
        }
    }
}

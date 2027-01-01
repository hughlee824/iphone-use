import XCTest
@testable import IPhoneUseCore

final class TextInputSpaceTests: XCTestCase {
    private let layouts = KeyboardInventory(current: .pinyin, available: [.pinyin, .latin], multiline: true)

    private func preferWhole(_ text: String, limit: String, original: String = "", mode: String = "insert",
                             selection: Range<Int>? = nil) throws -> Bool {
        let plan = try XCTUnwrap(KeyboardRoute(layouts).make(text))
        let space = try XCTUnwrap(TextInputSpace(labels: [limit], original: original, selection: selection))
        return plan.prefersWholeEdit(space: space, mode: mode, priorClipping: false)
    }

    func testSpellingReservationsIncludeSyllableBoundariesAndCommittedSegments() throws {
        for (text, peak) in [("中文", 9), ("苹果", 8), ("茶", 3), ("久未见面", 11), ("茶\n🍰", 9)] {
            XCTAssertTrue(try preferWhole(text, limit: "0 / \(peak - 1)"))
            XCTAssertFalse(try preferWhole(text, limit: "0 / \(peak)"))
        }
        XCTAssertTrue(try preferWhole("茶", limit: "１ ／ ３ 字", original: "客"))
        XCTAssertFalse(try preferWhole("茶", limit: "1 of 3", original: "客", mode: "replace"))
        XCTAssertFalse(try preferWhole("茶", limit: "1 / 3", original: "客", selection: 0..<1))
        XCTAssertTrue(try preferWhole("茶", limit: "1 / 3", original: "客", mode: "append", selection: 0..<1))
    }

    func testCountUnitsSelectionAndNoSplittingJoinedEmoji() throws {
        let existing = "👩🏾‍💻"
        let length = existing.utf16.count
        XCTAssertFalse(try preferWhole("茶", limit: "1 / 4 characters", original: existing))
        let counter = "\(length) / \(length + 1) UTF-16"
        XCTAssertTrue(try preferWhole("茶", limit: counter, original: existing))
        XCTAssertFalse(try preferWhole("茶", limit: counter, original: existing, selection: 0..<length))
        XCTAssertTrue(try preferWhole("茶", limit: counter, original: existing, selection: 0..<2))
        XCTAssertTrue(try preferWhole("茶", limit: counter, original: existing, selection: 0..<100))
        XCTAssertTrue(try preferWhole("🍵茶", limit: "0 / 4 UTF16"))
        XCTAssertFalse(try preferWhole("🍵茶", limit: "0 / 4"))
    }

    func testAmbiguityOrStaleCountersNeverChangeNormalRouting() {
        for labels in [[], ["1 / 8"], ["0/10", "0/3"], ["0/0"], ["Version 0/7"], ["0/1/2027"], ["0:07"]] {
            let space = TextInputSpace(labels: labels, original: "")
            XCTAssertNil(space)
            let request = TextInputPlanner(text: "中文", mode: "replace", canInsert: false,
                                           canSetValue: false, space: space)
            guard case .keyboard = request.plan(layouts) else { return XCTFail("Unexpected override") }
        }
        XCTAssertNotNil(TextInputSpace(labels: ["0 / 6", "0/6", "12 / 20"], original: ""))
    }

    func testNarrowFieldChangesOnlyTheTransportAndPrefersAvailableProvider() throws {
        let space = try XCTUnwrap(TextInputSpace(labels: ["0/1"], original: ""))
        for text in ["中文", "🙂", "茶\n9", "123中文", "한국어9"] {
            var input = TextInputPlanner(text: text, mode: "replace", canInsert: false, canSetValue: true, space: space)
            guard case .paste = input.plan(layouts) else { return XCTFail("Need one whole edit") }
            input = TextInputPlanner(text: text, mode: "replace", canInsert: true, canSetValue: true, space: space)
            guard case .extensionInsert = input.plan(layouts) else { return XCTFail("Use available provider") }
            XCTAssertEqual(input.text, text)
        }
        for text in ["12345", "https://example.org", "a-2", "7\n8"] {
            let input = TextInputPlanner(text: text, mode: "insert", canInsert: false, canSetValue: true,
                                         space: space, priorClipping: true)
            guard case .keyboard = input.plan(layouts) else { return XCTFail("Direct keys do not compose") }
        }
    }

    func testClippingEvidenceIsLimitedToTheActiveSpellingAndRedactsText() throws {
        let plan = try XCTUnwrap(KeyboardRoute(layouts).make("久未见面"))
        let progress = try XCTUnwrap(plan.clipping(completed: 2, requested: "久未见面", mode: "replace",
                                                   original: nil, observed: "久未jian\u{2006}m"))
        XCTAssertEqual(progress, ["committedCharacters": 2, "remainingCharacters": 2,
                                  "retainedLetters": 5, "spellingLetters": 8])
        for value in ["久未", "久未jianmian", "久未jian\u{2006}mian", "", "久未jian ", "久未a", "X久未ji"] {
            XCTAssertNil(plan.clipping(completed: 2, requested: nil, mode: "replace", original: nil, observed: value))
        }
        let partial = try XCTUnwrap(KeyboardRoute(layouts).make("🍓🍵"))
        XCTAssertEqual(partial.clipping(completed: 0, requested: nil, mode: "insert", original: "",
                                        observed: "cao\u{2006}")?["retainedLetters"], 3)
        XCTAssertNil(partial.clipping(completed: 1, requested: nil, mode: "insert", original: "", observed: "cao"))
        XCTAssertNil(partial.clipping(completed: 0, requested: nil, mode: "append", original: "cao", observed: "cao"))
        let request = TextInputPlanner(text: "🍓🍵", mode: "insert", canInsert: false, canSetValue: false,
                                       priorClipping: true)
        guard case .paste = request.plan(layouts) else { return XCTFail("Expected a new whole edit") }
    }

    func testCandidateExhaustionAddsAdviceWithoutRepeatingKeysOrClaimingSuccess() throws {
        let plan = try XCTUnwrap(KeyboardRoute(layouts).make("中文"))
        var events = 0
        let driver = KeyboardComposition(mode: "insert", originalValue: "", requested: "中文",
                                         read: { _ in .init(keyboard: nil, value: "zhon") },
                                         send: { _ in events += 1; return [:] })
        XCTAssertThrowsError(try driver.run(plan)) { error in
            let failure = error as? ActionFailure
            XCTAssertEqual(failure?.code, "native_ime_selection")
            XCTAssertEqual(failure?.possiblyExecuted, true)
            let facts = failure?.result
            XCTAssertEqual(facts?["transportStatus"] as? String, "uncertain")
            XCTAssertEqual((facts?["possibleClipping"] as? [String: Int])?["retainedLetters"], 4)
            XCTAssertEqual(facts?["keyboardReleaseQueued"] as? Bool, true)
        }
        XCTAssertEqual(events, 1)
    }
}

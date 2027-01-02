import XCTest
@testable import IPhoneUseCore

final class KeyboardTransactionTests: XCTestCase {
    private func sample(_ labels: [String], external: Bool = false, visible: Bool = true) -> [AXNode] {
        let app = AXNode(index: 0, parent: nil, role: "application",
                         attributes: ["nativeElement": ["pid": 9], "externalProcessReference": false])
        return [app] + labels.enumerated().map { offset, label in
            let attributes: TaskReply = [
                "label": label, "visible": visible, "externalProcessReference": external,
                "nativeElement": ["pid": 9, "objectID": String(offset + 1)] as TaskReply,
                "nativeAttributes": ["5003": "UIAccessibilityElementKBKey"]
            ]
            return AXNode(index: offset + 1, parent: 0, role: "key", attributes: attributes)
        }
    }

    func testKeyLayoutNeedsNeitherResponderNorNewControlLookup() {
        let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init)
        let state = NativeKeyboardSession.State.layout(sample(alphabet), editor: nil)
        XCTAssertEqual(state.source, .latin)
        XCTAssertNil(state.space)
        XCTAssertFalse(state.multiline)
        let pinyin = sample(["选拼音", "确定"])
        XCTAssertEqual(NativeKeyboardSession.State.layout(pinyin, editor: nil).source, .pinyin)
        for nodes in [sample(["abc", "Return"]), sample(alphabet, external: true), sample(alphabet, visible: false)] {
            XCTAssertEqual(NativeKeyboardSession.State.layout(nodes, editor: nil).source, .unknown)
        }
    }

    func testNestedTimingsRetainInterruptedReadWithoutRecordingKeys() throws {
        let transaction = KeyboardTransaction()
        transaction.reusedLayout = true
        transaction.preparationMs = 45
        var facts = TaskReply()
        enum Missing: Error { case value }
        XCTAssertThrowsError(try transaction.time(.planning) {
            try transaction.time(.menu) { throw Missing.value }
        })
        transaction.finish(nil, canSend: false, facts: &facts)
        let receipt = try XCTUnwrap(facts["keyboardTransaction"] as? TaskReply)
        XCTAssertEqual(receipt["reusedLayout"] as? Bool, true)
        XCTAssertEqual(receipt["counts"] as? [String: Int], ["menu": 1, "planning": 1])
        XCTAssertEqual(receipt["preparationMs"] as? Double, 45)
        XCTAssertNil(facts["inputSource"])
    }
}

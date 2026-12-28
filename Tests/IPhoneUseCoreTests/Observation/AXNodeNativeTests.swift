import XCTest
@testable import IPhoneUseCore

final class AXNodeNativeTests: XCTestCase {
    private func field(_ pid: Int = 41, object: String? = nil, external: Bool? = nil,
                       focused: Bool? = nil) -> AXNode {
        var token: [String: Any] = ["pid": pid]
        token["objectID"] = object
        var attributes: [String: Any] = ["nativeElement": token]
        attributes["externalProcessReference"] = external
        attributes["keyboardFocus"] = focused
        return AXNode(index: 0, parent: nil, role: "text_field", attributes: attributes)
    }

    func testProcessHintIsIndependentOfExternalStatusAndObjectIdentity() {
        XCTAssertEqual(field().nativeProcessID, 41)
        XCTAssertNil(field().nativeObject)
        XCTAssertEqual(field().processIDUnlessExternal, 41)
        XCTAssertNil(field().confirmedLocalProcessID)
        XCTAssertEqual(field(external: false).confirmedLocalProcessID, 41)
        XCTAssertNil(field(external: true).processIDUnlessExternal)
        XCTAssertNil(field(external: true).confirmedLocalProcessID)
        XCTAssertNil(field(0, object: "9").nativeObject)
    }

    func testNumericAliasesKeepTheirOriginalSpelling() throws {
        let first = try XCTUnwrap(field(object: "0023").nativeObject)
        let second = try XCTUnwrap(field(object: "23").nativeObject)
        XCTAssertEqual(first.number, second.number)
        XCTAssertEqual(first.objectID, "0023")
        XCTAssertEqual(first.pid, 41)
        for invalid in ["", "0", "-1", "1.2", "18446744073709551616"] {
            XCTAssertNil(field(object: invalid).nativeObject)
        }
    }

    func testKeyboardFocusIsUniqueAcrossTheWholeProjection() {
        let focused = field(focused: true)
        XCTAssertNil(AXNode.keyboardFocus(in: [field(), field(focused: false)]))
        XCTAssertEqual(AXNode.keyboardFocus(in: [field(), focused])?.nativeProcessID, 41)
        XCTAssertNil(AXNode.keyboardFocus(in: [focused, focused]))
    }
}

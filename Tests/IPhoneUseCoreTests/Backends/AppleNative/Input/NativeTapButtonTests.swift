import XCTest
@testable import IPhoneUseCore

final class NativeTapButtonTests: XCTestCase {
    private let generation = UUID().uuidString
    private let point = CGPoint(x: 195.5, y: 418)
    private let screen = CGRect(x: 0, y: 0, width: 390, height: 844)
    private let frame = ["x": 145, "y": 396, "width": 100, "height": 44]
    private var native: [String: Any] {
        ["2001": "Next", "2003": frame, "2004": 1, "2006": "Off", "5019": "next",
         "2025": true, "3003": "test.app", "5003": "UIButton", "5004": "UIControl"]
    }
    private var lease: [String: String] {
        ["generation": generation, "state": "current", "requestID": UUID().uuidString]
    }

    private func node(_ changes: [String: Any] = [:], raw: [String: Any] = [:], index: Int = 0,
                      parent: Int? = nil, unqueried: Bool = false) throws -> AXNode {
        var attributes = native.merging(raw) { _, value in value }
        if unqueried { attributes.removeValue(forKey: "2025") }
        var fields = try AXPSnapshot.attributes(attributes)
        fields["nativeElement"] = ["pid": 42, "objectID": String(17 + index), "application": false] as [String: Any]
        fields["attributeSource"] = "axp-native-snapshot"
        fields.merge(changes) { _, value in value }
        return AXNode(index: index, parent: parent, role: "button", attributes: fields)
    }

    private func button(_ nodes: [AXNode], metadata: [String: Any] = [:]) -> NativeTapButton? {
        var info: [String: Any] = [
            "axStatus": "available", "axApplicationBundleId": "test.app", "axCleanup": ["connectionLease": lease],
            "displayRotation": "rot0", "nativeRotation": "rot0", "sourceTruncated": false
        ]
        info.merge(metadata) { _, value in value }
        let source = CapturedObservation(nodes: nodes, metadata: info, screenshot: Data())
        return NativeTapButton(source, point: point)
    }

    private func reply(_ changes: [String: Any] = [:], hit: [String: Any] = [:],
                       raw: [String: Any] = [:]) throws -> [String: Any] {
        var target: [String: Any] = [
            "x": Double(point.x), "y": Double(point.y), "pid": 42, "objectID": "17", "application": false,
            "attributes": native.merging(raw) { _, value in value }
        ]
        target.merge(hit) { _, value in value }
        let display: [String: Any] = [
            "displayID": 1, "displayUniqueID": "panel", "x": 0, "y": 0, "width": 390, "height": 844
        ]
        var result: [String: Any] = [
            "version": 1, "deviceID": "test", "connectionLease": lease, "display": display, "tapHit": target
        ]
        result.merge(changes) { _, value in value }
        return try jsonObject(jsonData(result))
    }

    private func matches(_ button: NativeTapButton, _ reply: [String: Any]) -> Bool {
        button.matches(reply, device: "test", displayID: 1, uniqueID: "panel", screen: screen)
    }

    func testUniqueVisibleButtonMatchesANewRequestOnTheSameLease() throws {
        let offPoint = try node(raw: ["2003": ["x": 10, "y": 20, "width": 100, "height": 44]], index: 1)
        let target = try XCTUnwrap(button([node(), offPoint]))
        XCTAssertTrue(try matches(target, reply()))
    }

    func testVisibleRowCannotStandInForASeparateButtonAtTheSamePoint() throws {
        let row = try node()
        let info: [String: Any] = ["2001": "Info", "2003": ["x": 188, "y": 410, "width": 16, "height": 16]]
        let child = try node(raw: info, index: 1, parent: 0, unqueried: true)
        XCTAssertNil(button([row, AXNode(index: 1, parent: 0, role: "unknown", attributes: child.attributes)]))
        XCTAssertNil(try button([row, node(raw: ["2025": NSNull()], index: 1, parent: 0)]))
        XCTAssertNil(try button([row, node(index: 1, unqueried: true)]))
        XCTAssertNotNil(try button([row, node(raw: ["2025": false], index: 1, parent: 0)]))
        let elsewhere = ["2003": ["x": 154, "y": 410, "width": 16, "height": 16]]
        XCTAssertNotNil(try button([row, node(raw: elsewhere, index: 1, parent: 0, unqueried: true)]))
    }

    func testUnqueriedBackgroundButtonDoesNotHideUniqueForegroundCandidate() throws {
        let window = AXNode(index: 0, parent: nil, role: "window", attributes: [:])
        let back = AXNode(index: 1, parent: 0, role: "unknown", attributes: [:])
        let front = AXNode(index: 3, parent: 0, role: "unknown", attributes: [:])
        let original = try node(index: 4, parent: 3)
        let background = try node(index: 2, parent: 1, unqueried: true)
        XCTAssertNotNil(button([window, back, background, front, original]))
        let unresolved = try node(raw: ["2025": NSNull()], index: 2, parent: 1)
        XCTAssertNil(button([window, back, unresolved, front, original]))
        let sibling = try node(index: 5, parent: 3, unqueried: true)
        XCTAssertNil(button([window, back, background, front, original, sibling]))
        let active = try node(raw: ["2003": ["x": 0, "y": 20, "width": 44, "height": 44]], index: 5, parent: 1)
        XCTAssertNil(button([window, back, background, front, original, active]))
    }

    func testMissingPartialTruncatedOrAmbiguousSourceCannotBeReplacedByPointHit() throws {
        let original = try node()
        XCTAssertNil(button([]))
        XCTAssertNil(try button([original, node(index: 1)]))
        let changes: [[String: Any]] = [
            ["axStatus": "partial"], ["axStatus": "unavailable"], ["sourceTruncated": true],
            ["nativeRotation": "rot90"], ["displayRotation": "rot90"], ["axApplicationBundleId": "other.app"],
            ["axCleanup": NSNull()], ["axCleanup": ["connectionLease": ["generation": generation, "state": "retired"]]]
        ]
        for change in changes {
            XCTAssertNil(button([original], metadata: change), "\(change)")
        }
    }

    func testAXAliasesOfTheSameButtonCanUseOneCurrentPointHit() throws {
        let first = try node()
        let token = try XCTUnwrap(first.attributes["nativeElement"])
        let alias = try node(["nativeElement": token], index: 1)
        let selected = try XCTUnwrap(button([first, alias]))
        XCTAssertTrue(try matches(selected, reply()))
        XCTAssertNil(try button([first, node(["nativeElement": token, "enabled": false], index: 1)]))
        XCTAssertNil(try button([first, node(["nativeElement": token], raw: ["2006": "On"], index: 1)]))
        XCTAssertNil(try button([first, node(["nativeElement": token], raw: ["2001": "Send"], index: 1)]))
    }

    func testSourceMustHaveNativeButtonIdentityAndConsistentVisibilityAndGeometry() throws {
        let changes: [[String: Any]] = [
            ["nativeElement": NSNull()], ["externalProcessReference": true], ["attributeSource": "other"],
            ["enabled": false], ["visible": false], ["frame": frame.merging(["x": 146]) { _, value in value }]
        ]
        for change in changes {
            XCTAssertNil(try button([node(change)]), "\(change)")
        }
        XCTAssertNil(try button([node(raw: ["2004": 64])]))
        XCTAssertNil(try button([node(raw: ["2004": 0x101])]))
        XCTAssertNil(try button([node(raw: ["2001": "", "5019": ""])]))
        XCTAssertNil(try button([node(["visible": true], raw: ["2025": false])]))
        XCTAssertNil(try button([node(raw: ["2003": ["x": 10, "y": 20, "width": 100, "height": 44]])]))
    }

    func testReplyMustBelongToSameWorkerDeviceAndDisplay() throws {
        let target = try XCTUnwrap(button([node()]))
        let changes: [[String: Any]] = [
            ["connectionLease": ["state": "current", "generation": UUID().uuidString]],
            ["connectionLease": ["state": "retired", "generation": generation]],
            ["connectionLease": NSNull()], ["deviceID": "other"], ["tapHit": NSNull()]
        ]
        for change in changes {
            XCTAssertFalse(try matches(target, reply(change)), "\(change)")
        }
        let live = try reply()
        XCTAssertFalse(target.matches(live, device: "test", displayID: 2, uniqueID: "panel", screen: screen))
        XCTAssertFalse(target.matches(live, device: "test", displayID: 1, uniqueID: "other", screen: screen))
        XCTAssertFalse(target.matches(live, device: "test", displayID: 1, uniqueID: "panel", screen: .zero))
    }

    func testChangedHitPointIdentityOrApplicationCannotMatch() throws {
        let target = try XCTUnwrap(button([node()]))
        let changes: [[String: Any]] = [
            ["x": 196], ["y": 419], ["pid": 43], ["objectID": "18"], ["application": true], ["attributes": NSNull()]
        ]
        for change in changes {
            XCTAssertFalse(try matches(target, reply(hit: change)), "\(change)")
        }
    }

    func testSameIdentityStillRejectsMovementSelectionOrVisibilityChanges() throws {
        let target = try XCTUnwrap(button([node()]))
        let changes: [[String: Any]] = [
            ["2003": frame.merging(["y": 397]) { _, value in value }], ["2004": 9], ["2004": 0x101], ["2006": "On"],
            ["2001": "Back"], ["5019": "back"], ["2025": false], ["2025": NSNull()], ["3003": "other.app"]
        ]
        for change in changes {
            XCTAssertFalse(try matches(target, reply(raw: change)), "\(change)")
        }
    }
}

import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

final class BatchFindTests: XCTestCase {
    private let screen = ScreenRect(CGRect(x: 0, y: 0, width: 390, height: 844))
    private let list = ScreenRect(CGRect(x: 20, y: 90, width: 350, height: 600))
    private let labels = ["A", "B", "C", "D", "E", "F"]

    private func item(
        _ ref: String, parent: String? = "e2", role: String = "text", label: String = "",
        top: CGFloat = 460, identity: String? = "extra", focused: Bool = false
    ) -> BatchElement {
        BatchElement(
            ref: ref, parent: parent, role: role, label: label, value: nil,
            rect: ScreenRect(CGRect(x: 30, y: top, width: 330, height: 50)), identity: identity, focused: focused)
    }

    private func frame(
        _ observation: String = "o1", rows: [String]? = nil, ref: String = "e2", identity: String? = "list",
        role: String = "table", bounds: ScreenRect? = nil, extra: [BatchElement] = []
    ) -> BatchFrame {
        var elements = [
            BatchElement(ref: "e1", parent: nil, role: "window", label: "", value: nil,
                         rect: screen, identity: nil, focused: false),
            BatchElement(ref: ref, parent: "e1", role: role, label: "", value: nil, rect: bounds ?? list,
                         identity: identity, focused: false)
        ]
        for (index, label) in (rows ?? labels).enumerated() {
            elements.append(item("e\(index + 3)", parent: ref, role: "cell", label: label,
                                 top: CGFloat(110 + 100 * index), identity: "row-\(label)"))
        }
        return BatchFrame(observation: observation, screen: screen, elements: elements + extra)
    }

    func testFreshCoordinatesAndBindingFollowTheContainerNotTheOldRef() throws {
        var search = BatchFind(container: "e2", label: "I")
        let first = try XCTUnwrap(search.next(in: frame()))
        XCTAssertEqual(first["reference"] as? String, "o1")
        let start = try XCTUnwrap(first["fromY"] as? Double)
        let end = try XCTUnwrap(first["toY"] as? Double)
        XCTAssertGreaterThan(start, end)
        XCTAssertLessThan(start, list.cgRect.maxY - 32)
        XCTAssertGreaterThan(end, list.cgRect.minY + 32)
        XCTAssertEqual(first["fromX"] as? Double, first["toX"] as? Double)
        XCTAssertEqual(first["fromX"] as? Double, Double(list.cgRect.midX))
        XCTAssertNoThrow(try DeviceAction(operation: "swipe", request: first, allowScreenText: true))
        let next = frame("o2", rows: ["C", "D", "E", "F", "G", "H"], ref: "e20")
        XCTAssertEqual(try search.next(in: next)?["reference"] as? String, "o2")
        XCTAssertNil(try search.next(in: frame("o3", rows: ["D", "E", "F", "G", "H", "I"])))
        XCTAssertThrowsError(try search.next(in: frame("o4")))
    }

    func testExactVisibleLabelInsideContainerOnly() throws {
        let group = item("e10", role: "group", top: 200)
        let nested = item("e11", parent: "e10", role: "button", label: "蓝牙", top: 200, identity: "bluetooth")
        var match = BatchFind(container: "e2", label: "蓝牙")
        XCTAssertNil(try match.next(in: frame(role: "collection_view", extra: [group, nested])))
        var covered = BatchFind(container: "e2", label: "蓝牙")
        let sibling = item("e15", role: "group", top: 200, identity: "overlay")
        XCTAssertThrowsError(try covered.next(in: frame(extra: [group, nested, sibling])))
        let foreign = item("e12", parent: "e1", label: "蓝牙", top: 10)
        var scoped = BatchFind(container: "e2", label: "蓝牙")
        XCTAssertNotNil(try scoped.next(in: frame(role: "scroll_view", extra: [foreign])))
        var partial = BatchFind(container: "e2", label: "蓝")
        XCTAssertNotNil(try partial.next(in: frame(extra: [nestedLabel()])))
    }

    private func nestedLabel() -> BatchElement {
        item("e12", label: "蓝牙", top: 170)
    }

    func testAmbiguousMissingIdentityAndClippedTargetStop() {
        for extra in [
            [nestedLabel(), item("e13", label: "蓝牙", identity: "second")],
            [item("e12", label: "蓝牙", identity: nil)],
            [item("e12", label: "蓝牙", top: 65)], [item("e12", label: "蓝牙", top: 800)]
        ] {
            var search = BatchFind(container: "e2", label: "蓝牙")
            XCTAssertThrowsError(try search.next(in: frame(extra: extra)))
        }
    }

    func testUnsafeListOrGestureDoesNotProduceCoordinates() {
        let small = ScreenRect(CGRect(x: 20, y: 90, width: 90, height: 120))
        let clipped = ScreenRect(CGRect(x: -1, y: 90, width: 350, height: 600))
        for input in [
            frame(role: "group"), frame(identity: nil), frame(bounds: small), frame(bounds: clipped),
            frame(rows: ["A", "A", "A", "A"]), frame(rows: ["A"]),
            frame(extra: [item("e20", role: AXPSnapshot.role(["5004": "UISlider"]))]),
            frame(extra: [item("e20", role: "group")]),
            frame(extra: [item("e20", role: "slider")]), frame(extra: [item("e20", role: "scroll_view")]),
            frame(extra: [item("e20", role: "keyboard", top: 700)]),
            frame(extra: [item("e20", parent: "e1", role: "button")]),
            frame(extra: [item("e20", parent: "e1", role: "alert", top: 10)]),
            frame(extra: [item("e20", role: "text_field", top: 100, focused: true)])
        ] {
            var search = BatchFind(container: "e2", label: "G")
            XCTAssertThrowsError(try search.next(in: input))
        }
    }

    func testUnstableLabelCannotCompleteSearch() {
        var input = frame()
        input.stable = false
        var search = BatchFind(container: "e2", label: "A")
        XCTAssertThrowsError(try search.next(in: input))
    }

    func testTargetAppearanceAloneDoesNotProveProgress() throws {
        let fresh = ["B", "C", "D", "E", "F", "G"]
        for input in [
            frame("o1", rows: fresh), frame("o2", rows: fresh, identity: "replacement"),
            frame("o2", rows: ["A", "B", "C", "D", "E", "G"]),
            frame("o2", rows: ["G", "A", "B", "C", "D", "E"]),
            frame("o2", rows: ["B", "D", "C", "E", "F", "G"]),
            frame("o2", rows: ["F", "G", "H", "I", "J", "K"]),
            frame("o2", rows: ["B", "C", "D", "E", "F"]),
            frame("o2", rows: fresh, bounds: ScreenRect(CGRect(x: 20, y: 75, width: 350, height: 600)))
        ] {
            var search = BatchFind(container: "e2", label: "G")
            XCTAssertNotNil(try search.next(in: frame()))
            XCTAssertThrowsError(try search.next(in: input))
            XCTAssertThrowsError(try search.next(in: frame("o3", rows: fresh)))
        }
    }

    func testNoFifthSwipeButFourthResultCanMatch() throws {
        let all = labels + ["G", "H", "I", "J"]
        for goal in ["J", "Missing"] {
            var search = BatchFind(container: "e2", label: goal)
            for index in 0..<4 {
                let page = frame("o\(index + 1)", rows: Array(all[index..<(index + 6)]))
                XCTAssertNotNil(try search.next(in: page))
            }
            let final = frame("o5", rows: Array(all.suffix(6)))
            if goal == "J" {
                XCTAssertNil(try search.next(in: final))
            } else {
                XCTAssertThrowsError(try search.next(in: final)) {
                    XCTAssertEqual(($0 as? IPhoneUseError)?.code, "batch_find_limit")
                }
            }
        }
    }
}

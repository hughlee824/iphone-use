import XCTest
@testable import IPhoneUseCore

final class TaskLookupTests: XCTestCase {
    private func line(_ label: String, left: CGFloat = 25, top: CGFloat = 244) -> TaskLine {
        TaskLine(text: label, box: CGRect(x: left, y: top, width: 72, height: 23), confidence: 0.43)
    }

    func testSplitAndInexactLabelsOnlyRequestASupplementOnOneRow() {
        func matches(_ lines: [TaskLine]) -> Bool {
            TaskVision(lines: lines, body: Data(), header: Data(), height: 844).suggestsRow("Parks & Trails")
        }
        XCTAssertTrue(matches([line("Parks"), line("Trails", left: 110)]))
        XCTAssertTrue(matches([line("Trails", left: 110), line("Parks")]))
        XCTAssertTrue(matches([line("Parks & TraiIs")]))
        XCTAssertTrue(matches([line("Map · Parks & Trails • 2")]))
        XCTAssertFalse(matches([line("Parks"), line("Trails", left: 270)]))
        XCTAssertFalse(matches([line("Parks"), line("Trails", left: 110, top: 315)]))
        XCTAssertFalse(matches([line("Parks & Trails", top: 0)]))
        XCTAssertFalse(matches([line("Parks"), line("Paths", left: 105)]))
    }

    private func pending(_ change: TaskReply = [:], top: Int = 221, role: String = "cell") -> [AXNode] {
        var raw: TaskReply = ["label": "Gardens, Nearby", "candidateVisibilityUnknown": true,
                              "frame": ["x": 12, "y": top, "width": 240, "height": 44]]
        raw.merge(change) { _, new in new }
        return [AXNode(index: 0, parent: nil, role: role, attributes: raw)]
    }

    func testUnknownVisibilitySuppliesOnlyAComparisonKey() throws {
        let host = try TaskHarness()
        var frame = host.frame(1)
        for nodes in [pending(["hidden": true]), pending(["externalProcessReference": true]), pending(top: 900),
                      pending(["visible": false]), pending(role: "text_field"), pending(role: "key")] {
            XCTAssertNil(TaskFrame.pendingRows(nodes, in: frame.bounds))
        }
        frame.pendingRowKeys = TaskFrame.pendingRows(pending(), in: frame.bounds)
        XCTAssertTrue(frame.awaitingRow("Gardens"))
        XCTAssertFalse(frame.awaitingRow("Garden"))
        let step = try TaskStep(["op": "navigate", "text": "Gardens"])
        XCTAssertNil(try TaskPage(frame, result: [:]).target(step, allowVision: false))
        let data = try JSONEncoder().encode(frame)
        XCTAssertFalse(try XCTUnwrap(String(data: data, encoding: .utf8)).contains("Gardens"))
    }

    func testOptionalHintsNeverDisplaceVisibleControlsOrIncreaseTheLimit() throws {
        let host = try TaskHarness()
        var frame = host.frame(1, [TaskHarness.row("Flowers", 160)])
        let size = try frame.encoded().count
        frame.pendingRowKeys = TaskFrame.pendingRows(pending(), in: frame.bounds)
        frame.singlePageList = true
        XCTAssertGreaterThan(try frame.encoded().count, size)
        let visible = try JSONDecoder().decode(TaskFrame.self, from: frame.encoded(limit: size))
        XCTAssertEqual(visible.elements.first?.label, "Flowers")
        XCTAssertNil(visible.pendingRowKeys)
        XCTAssertNil(visible.singlePageList)
        XCTAssertThrowsError(try frame.encoded(limit: size - 1))
    }

    func testOnlyAnIdentifiedVerticalListCanDescribeItsOwnExtent() throws {
        let host = try TaskHarness()
        func hint(_ title: String, height: Int = 710, parent: String = "table") -> Bool {
            let list = AXNode(index: 0, parent: nil, role: parent, attributes: [:])
            let bar = AXNode(index: 1, parent: 0, role: "unknown", attributes: [
                "label": title, "frame": ["x": 360, "y": 65, "width": 24, "height": height]
            ])
            return TaskFrame.hasSinglePageList([list, bar], in: host.screen.cgRect)
        }
        XCTAssertTrue(hint("Vertical scroll bar, 1 page"))
        XCTAssertTrue(hint("垂直滚动条，1 页", parent: "collection_view"))
        XCTAssertFalse(hint("Horizontal scroll bar, 1 page"))
        XCTAssertFalse(hint("Vertical scroll bar, 11 pages"))
        XCTAssertFalse(hint("Vertical scroll bar, 1 page", height: 105))
        XCTAssertFalse(hint("Vertical scroll bar, 1 page", parent: "cell"))
    }

    func testShortListReturnsAMissingNavigationLabelToTheThreadBeforeSpeculativeSwipes() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Inspect available colors"])
        control.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["route": ["Choose color"]]) })
        var initial = host.frame(1, [TaskHarness.row("Palette", 65, role: "button")])
        initial.singlePageList = true
        let target = try TaskStep(["op": "navigate", "text": "Palette"])
        planner.decisions = [
            TaskDecision(steps: [target], note: "Open the chooser", outcome: .act, sources: ["o1"]),
            TaskDecision(steps: [], note: "Blue", outcome: .answer, sources: ["o2"])
        ]
        host.replies = try [host.reply(initial),
                            host.reply(host.frame(2, [TaskHarness.row("Blue", 181)]), source: "o1",
                                       facts: ["contactReleaseQueued": true])]
        let report = try host.continuous(control, planner: planner)
        XCTAssertEqual(report["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        XCTAssertEqual(planner.images, [Data([1]), Data([2])])
        XCTAssertEqual(planner.contexts.first?["readOnly"] as? Bool, false)
    }

    private func run(_ host: TaskHarness) throws -> TaskReply {
        let planner = TaskPlannerStub()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Inspect Gardens"])
        control.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["route": ["Gardens"]]) })
        planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer)]
        return try host.continuous(control, planner: planner)
    }

    private var destination: [TaskElement] {
        [TaskHarness.row("Thyme", 190), TaskHarness.row("Basil", 265, ref: "e2")]
    }

    func testMissOnPartialOrUnverifiedAXLooksBeforeMoving() throws {
        for mode in ["partial", "unknown", "ready", "late", "visual"] {
            let host = try TaskHarness()
            let row = TaskHarness.row("Gardens", 340)
            var cue = line("Gardens")
            if mode == "visual" { cue.confidence = 0.9 }
            var origin = host.frame(1, mode == "ready" ? [row] : [], lines: [cue])
            origin.partial = ["partial", "ready"].contains(mode)
            if ["unknown", "ready"].contains(mode) {
                origin.pendingRowKeys = TaskFrame.pendingRows(pending(), in: origin.bounds)
            }
            host.replies = [try host.reply(origin)]
            if mode != "ready" { host.replies.append(try host.reply(host.frame(2, [row]))) }
            let ref = mode == "ready" ? "o1" : "o2"
            host.replies.append(try host.reply(host.frame(3, destination), source: ref))
            let result = try run(host)
            XCTAssertEqual(result["ok"] as? Bool, true, mode)
            XCTAssertEqual(host.calls, ["batch-inspect"] + (mode == "ready" ? [] : ["observe"]) + ["tap"])
            XCTAssertEqual(host.fields.last?["reference"] as? String, ref)
            XCTAssertEqual(host.fields.last?["y"] as? CGFloat, row.box.midY)
        }
    }

    func testUnconfirmedPartialHintCannotTriggerAnotherLookupOrAnInputTarget() throws {
        let host = try TaskHarness()
        var first = host.frame(1, lines: [line("Gardens")])
        var second = host.frame(2, lines: [line("Gardens")])
        first.partial = true
        second.partial = true
        second.pendingRowKeys = TaskFrame.pendingRows(pending(), in: second.bounds)
        let row = TaskHarness.row("Gardens", 353)
        host.replies = try [
            host.reply(first), host.reply(second),
            host.reply(host.frame(3, lines: [line("Gardens", top: 165)]), source: "o2"),
            host.reply(host.frame(4, [row])), host.reply(host.frame(5, destination), source: "o4")
        ]
        let result = try run(host)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "observe", "swipe", "observe", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o4")
    }
}

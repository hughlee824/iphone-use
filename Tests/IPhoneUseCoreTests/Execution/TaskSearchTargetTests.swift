import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

final class TaskSearchTargetTests: XCTestCase {
    private let prompt = "Search the collection"
    private let query = "Blue spruce"

    private func bar(at top: CGFloat = 53, ref: String = "e1") -> TaskElement {
        var field = TaskHarness.row("", top, role: "text_field", ref: ref, value: prompt)
        field.state = "unknown"
        field.identifier = "catalog.search"
        field.identity = ref
        return field
    }

    private func opened(_ host: TaskHarness, _ index: Int, _ value: String, keyboard: Bool = true) -> TaskFrame {
        var input = TaskHarness.row("", 100, role: "text_view", ref: "e5", value: value, focused: true)
        input.identifier = "expanded"
        input.identity = "fresh"
        var frame = host.frame(index, [input, TaskHarness.row(query, 155, role: "cell", ref: "e7")])
        frame.inputKeyboard = keyboard ? SystemKeyboard(pinyin: true, choices: [], searchAction: true) : nil
        return frame
    }

    private func control(_ delegated: Bool, route: [String]) throws -> TaskController {
        let fields: TaskReply = ["queries": [query], "route": route, "before": ""]
        let goal = ["goal": "Look up a tree"]
        if !delegated {
            return try TaskController(entry: .local, fields: fields.merging(goal) { _, value in value })
        }
        let task = try TaskController(entry: .delegated, fields: goal)
        task.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(fields) })
        return task
    }

    func testQueryAndNavigationShareOneFocusOneEditAndKeyboardReturn() throws {
        for delegated in [true, false] {
            for route in [[], ["Search"], [prompt]] { try runSearch(delegated, route: route) }
        }
    }

    private func runSearch(_ delegated: Bool, route: [String]) throws {
        let host = try TaskHarness()
        let controller = try control(delegated, route: route)
        var complete = bar()
        complete.value = query.lowercased()
        let result = TaskHarness.row("Tree guide", 240, ref: "e2")
        let start = host.frame(1, [bar(), bar(ref: "e3")])
        let release = ["keyboardReleaseQueued": true]
        host.replies = try [
            host.reply(start),
            host.reply(opened(host, 2, ""), source: "o1", facts: ["contactReleaseQueued": true]),
            host.reply(opened(host, 3, query), source: "o2", facts: release),
            host.reply(host.frame(4, [complete, result]), source: "o3", facts: release)
        ]
        let planner = TaskPlannerStub()
        planner.decisions = [TaskDecision(steps: [], note: "Tree guide", outcome: .answer, sources: ["o4"])]
        let reply = try host.continuous(controller, planner: delegated ? planner : nil)
        XCTAssertEqual(reply["ok"] as? Bool, true, "\(route) \(reply["stopReason"] ?? "-")")
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "type", "press"])
        XCTAssertEqual(planner.contexts.count, delegated ? 1 : 0)
        guard host.calls.count == 4 else { return }
        XCTAssertEqual(host.fields[1]["reference"] as? String, "o1")
        XCTAssertEqual(host.fields[2]["reference"] as? String, route.isEmpty ? "o2" : "o2:e5")
        let prior = route.isEmpty ? "toolbarSearchText" : "expectedText"
        XCTAssertEqual(host.fields[2][prior] as? String, "")
        XCTAssertEqual(host.fields[2]["text"] as? String, query)
        XCTAssertNil(host.fields[2]["textMethod"])
        XCTAssertEqual(host.fields[3]["key"] as? String, "return")
        XCTAssertEqual(host.fields[3]["taskSearchReturn"] as? Bool, true)
        XCTAssertEqual(host.fields[3]["expectedText"] as? String, query)
        XCTAssertEqual(host.fields[3]["reference"] as? String, "o3")
    }

    func testExplicitEmptyBeforeIsRetainedAfterExpandingTheBar() throws {
        let host = try TaskHarness()
        host.replies = try [
            host.reply(host.frame(1, [bar()])),
            host.reply(opened(host, 2, "Earlier"), source: "o1", facts: ["contactReleaseQueued": true]),
            host.reply(opened(host, 3, query), source: "o2", facts: ["keyboardReleaseQueued": true]),
            host.reply(host.frame(4), source: "o3", facts: ["keyboardReleaseQueued": true])
        ]
        let reply = try host.continuous(control(false, route: []))
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "type", "press"])
        XCTAssertEqual(host.fields[2]["mode"] as? String, "insert")
        XCTAssertEqual(host.fields[2]["text"] as? String, query)
    }

    func testLocalSearchReturnDoesNotNeedToRecognizeAnAdjacentToolbarAgain() throws {
        let host = try TaskHarness()
        func toolbar(_ index: Int, _ value: String) -> TaskFrame {
            var frame = opened(host, index, value)
            let editor = frame.elements[0]
            frame.searchHint = TaskSearchAccessory(field: editor.rect, value: value, clear: nil, responder: editor,
                                                    submit: nil, toolbar: .visual)
            return frame
        }
        let result = TaskHarness.row("Search", 62, role: "search_field", value: query)
        host.replies = try [
            host.reply(toolbar(1, "")),
            host.reply(toolbar(2, query), source: "o1", facts: ["keyboardReleaseQueued": true]),
            host.reply(host.frame(3, [result]), source: "o2", facts: ["keyboardReleaseQueued": true])
        ]
        let reply = try host.continuous(control(false, route: []))
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "press"])
        XCTAssertEqual(host.fields.dropFirst().first?["taskSearchEdit"] as? Bool, true)
        XCTAssertEqual(host.fields.last?["taskSearchReturn"] as? Bool, true)
    }

    func testMissingSearchPrefixReturnsTheCurrentViewWithoutScrolling() throws {
        for delegated in [false, true] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let rows = (1...7).map { TaskHarness.row("Item \($0)", CGFloat($0 * 87), ref: "e\($0)") }
            host.replies = [try host.reply(host.frame(1, rows))]
            if !delegated { host.replies.append(["ok": true, "ticket": UUID().uuidString]) }
            planner.decisions = [TaskDecision(steps: [], note: "No entry", outcome: .blocked, sources: ["o1"])]
            let report = try host.continuous(control(delegated, route: ["Search"]), planner: delegated ? planner : nil)
            XCTAssertEqual(report["stopReason"] as? String, "task_target_missing")
            XCTAssertEqual(host.calls, delegated ? ["batch-inspect"] : ["batch-inspect", "batch-inspect"])
            if delegated {
                XCTAssertEqual(planner.images, [Data([1])])
                XCTAssertEqual(planner.contexts.first?["readOnly"] as? Bool, false)
            }
        }
    }

    func testLocalExpansionCanReplaceTheNativeBarAfterAReleasedFocusTap() throws {
        let host = try TaskHarness()
        var collapsed = TaskHarness.row("Search", 72, role: "search_field")
        collapsed.identity = "collapsed"
        var active = TaskHarness.row("Search", 130, role: "search_field", ref: "e8", value: "", focused: true)
        active.identity = "expanded"
        var typed = active
        typed.value = query
        typed.state = "nonempty"
        host.replies = try [
            host.reply(host.frame(1, [collapsed])),
            host.reply(host.frame(2, [active]), source: "o1", facts: ["contactReleaseQueued": true]),
            host.reply(host.frame(3, [typed]), source: "o2", facts: ["keyboardReleaseQueued": true])
        ]
        let task = try TaskController(entry: .local, fields: ["goal": "Filter", "queries": [query], "live": true])
        let result = try host.continuous(task)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "type"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
    }

    func testEmptyBeforeMeansInitialQueryAndNeverAuthorizesReplacement() throws {
        XCTAssertEqual(try TaskStep(["op": "query", "text": query, "before": ""]).before, "")
        XCTAssertEqual(try TaskRoute(["queries": [query], "before": ""]).compile().first?.before, "")
        for value: Any in [" ", true, NSNull()] {
            XCTAssertThrowsError(try TaskStep(["op": "query", "text": query, "before": value]))
            XCTAssertThrowsError(try TaskRoute(["queries": [query], "before": value]))
        }
    }

    func testPointAndSelectionTargetTheCurrentSearchWithoutLookingForListRows() throws {
        let host = try TaskHarness()
        let first = host.frame(1, [bar()])
        let locator = try TaskLocator(["x": 87, "y": 65], caption: prompt)
        let select = try TaskStep(["op": "select", "text": "o1:e1"])
        for delegated in [false, true] {
            let page = TaskPage(first, result: [:], controller: try control(delegated, route: []))
            XCTAssertEqual(try locator.locate(on: page, decision: page).point, locator.point)
            XCTAssertEqual(try page.selection(select, decision: first).point, bar().center)
        }
        let owner = try control(true, route: [])
        let moved = bar(at: 97, ref: "e6")
        let live = TaskPage(host.frame(2, [moved]), result: [:], controller: owner)
        let prior = TaskPage(first, result: [:])
        XCTAssertEqual(try locator.locate(on: live, decision: prior).point, locator.point)
        XCTAssertThrowsError(try live.selection(select, decision: first))
        let local = TaskPage(host.frame(3, [moved]), result: [:])
        XCTAssertEqual(try locator.locate(on: local, decision: prior).point, locator.point)
        XCTAssertThrowsError(try local.selection(select, decision: first))
        let other = TaskPage(host.frame(3, [bar(), moved]), result: [:], controller: owner)
        XCTAssertThrowsError(try other.searchField())
    }

    func testPlaceholderAloneCanLocateAHeaderButBodyTextCannot() throws {
        let host = try TaskHarness()
        var input = bar()
        input.identifier = ""
        var alias = bar(ref: "e2")
        alias.identifier = ""
        let first = TaskPage(host.frame(1, [input, alias]), result: [:])
        XCTAssertEqual(try first.searchField()?.ref, input.ref)
        XCTAssertEqual(try first.searchTarget(named: prompt)?.point, input.center)
        input.state = "nonempty"
        XCTAssertNil(try TaskPage(host.frame(2, [input]), result: [:]).searchField())
        var body = bar(at: 430)
        body.identifier = ""
        XCTAssertNil(try TaskPage(host.frame(3, [body]), result: [:]).searchField())
    }

    func testUpdatedVisualSearchUsesNewHeaderNotStalePointOrBodyCopy() throws {
        let host = try TaskHarness()
        let owner = try control(true, route: [])
        let first = host.frame(1, [bar()])
        let locator = try TaskLocator(["x": 87, "y": 65], caption: prompt)
        let top = TaskLine(text: "◯ " + prompt, box: CGRect(x: 25, y: 106, width: 190, height: 20))
        let body = TaskLine(text: prompt, box: top.box.offsetBy(dx: 0, dy: 250))
        let live = host.frame(2, lines: [top, body])
        var image = TaskFrame(observation: "o2", screen: live.screen, display: live.display,
                              bundle: nil, digest: live.digest, elements: [])
        image.screenOnly = true
        let data = try XCTUnwrap(host.reply(live)["result"] as? TaskReply)
        for controller in [owner, try control(false, route: [])] {
            let page = TaskPage(image, result: data, controller: controller) { bytes, _ in
                host.reads += 1
                return try XCTUnwrap(host.images[bytes])
            }
            let hit = try locator.locate(on: page, decision: TaskPage(first, result: [:]))
            XCTAssertEqual(hit.point, locator.point)
            XCTAssertEqual(try page.searchEntry()?.point, CGPoint(x: top.box.midX, y: top.box.midY))
        }
        XCTAssertEqual(host.reads, 2)
    }

    func testLocalScreenOnlyPointCanReachTopBarWithoutSeekingARow() throws {
        let host = try TaskHarness()
        let top = TaskLine(text: prompt, box: CGRect(x: 25, y: 45, width: 190, height: 22))
        let live = host.frame(1, lines: [top])
        var image = TaskFrame(observation: "o1", screen: live.screen, display: live.display,
                              bundle: nil, digest: live.digest, elements: [])
        image.screenOnly = true
        let data = try XCTUnwrap(host.reply(live)["result"] as? TaskReply)
        let page = TaskPage(image, result: data, controller: try control(false, route: [])) { bytes, _ in
            host.reads += 1
            return try XCTUnwrap(host.images[bytes])
        }
        let locator = try TaskLocator(["x": 96, "y": 51], caption: prompt)
        XCTAssertEqual(try locator.locate(on: page, decision: page).point, locator.point)
        XCTAssertEqual(host.reads, 0)
    }
}

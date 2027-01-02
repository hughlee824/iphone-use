import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskNavigationMemoryTests: XCTestCase {
    private let tap: TaskReply = ["contactReleaseQueued": true]
    private let keys: TaskReply = ["keyboardReleaseQueued": true]

    private func small(_ label: String, top: CGFloat, role: String, xPos: CGFloat = 326) -> TaskElement {
        let box = CGRect(x: xPos, y: top, width: 44, height: 44)
        return TaskElement(ref: "e8", role: role, label: label, rect: ScreenRect(box))
    }

    private func editor(_ value: String) -> TaskElement {
        let box = CGRect(x: 16, y: 724, width: 288, height: 42)
        return TaskElement(ref: "e9", role: "search_field", label: "Search", rect: ScreenRect(box),
                           value: value, focused: true, state: value.isEmpty ? "empty" : "nonempty")
    }

    private func run(_ host: TaskHarness, route: TaskRoute) throws -> TaskReply {
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Look up the requested details"])
        controller.routeReady = PreparedRoute(stop: {}, prepare: { route })
        let planner = TaskPlannerStub()
        planner.decisions = [TaskDecision(steps: [], note: "Read", outcome: .answer)]
        let reply = try host.continuous(controller, planner: planner)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(planner.contexts.count, 1)
        let context = try XCTUnwrap(planner.contexts.first)
        XCTAssertNil(context["obstacle"])
        return context
    }

    func testStartInsideObjectOrOpenItLocallyThenUseQualifiedMenuAction() throws {
        for fromParent in [true, false] {
            let host = try TaskHarness()
            var plan = try TaskRoute(["queries": ["summer"], "live": true])
            plan.criteria.scopeTitle = "North"
            plan.criteria.scopeType = "shared folder"
            var object = host.frame(2, [small("More", top: 45, role: "group"),
                                        small("More", top: 660, role: "button")])
            object.navigationTitles = ["North, (12), options"]
            let menu = host.frame(3, [small("Search", top: 46, role: "group"),
                                      TaskHarness.row("Search folder contents", 406, role: "unknown")])
            if fromParent {
                let text = TaskLine(text: "North", box: CGRect(x: 50, y: 250, width: 90, height: 26))
                let list = host.frame(1, [TaskHarness.row("Search", 48, role: "button")], lines: [text])
                host.replies = try [host.reply(list), host.reply(object, source: "o1", facts: tap)]
            } else {
                var first = host.frame(1, object.elements)
                first.navigationTitles = object.navigationTitles
                host.replies = try [host.reply(first)]
            }
            host.replies += try [host.reply(menu, source: fromParent ? "o2" : "o1", facts: tap),
                                 host.reply(host.frame(4, [editor("")]), source: "o3", facts: tap),
                                 host.reply(host.frame(5, [editor("summer")]), source: "o4", facts: keys)]
            let context = try run(host, route: plan)
            let taps = Array(repeating: "tap", count: fromParent ? 3 : 2)
            XCTAssertEqual(host.calls, ["batch-inspect"] + taps + ["type"])
            XCTAssertEqual(host.fields.dropLast().last?["y"] as? CGFloat, 428)
            XCTAssertEqual(host.fields[fromParent ? 2 : 1]["y"] as? CGFloat, 67)
            let history = try XCTUnwrap(context["navigationHistory"] as? TaskReply)
            XCTAssertEqual((history["visits"] as? [TaskReply])?.count, fromParent ? 3 : 2)
            XCTAssertFalse(quoted(history).contains("reference"))
        }
    }

    func testBlankOpeningHandsTheOneDeferredObservationBackToScopedLookup() throws {
        let host = try TaskHarness()
        var plan = try TaskRoute(["queries": ["summer"], "live": true])
        plan.criteria.scopeTitle = "North"
        plan.criteria.scopeType = "folder"
        var empty = host.frame(1)
        empty.deferredSearchEditor = true
        let object = host.frame(2, [TaskHarness.row("North", 230)])
        let menu = host.frame(3, [TaskHarness.row("North", 60, role: "heading"),
                                  TaskHarness.row("Search folder", 320, role: "unknown", ref: "e8")])
        host.replies = try [host.reply(empty), host.reply(object),
                            host.reply(menu, source: "o2", facts: tap),
                            host.reply(host.frame(4, [editor("")]), source: "o3", facts: tap),
                            host.reply(host.frame(5, [editor("summer")]), source: "o4", facts: keys)]
        _ = try run(host, route: plan)
        XCTAssertEqual(host.calls, ["batch-inspect", "observe", "tap", "tap", "type"])
        XCTAssertEqual(host.fields[2]["reference"] as? String, "o2")
    }

    func testScopeAmbiguityDoesNotChooseBetweenIndependentEntries() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Look up a project"])
        let items = [TaskHarness.row("North", 180), TaskHarness.row("North", 255, ref: "e2")]
        let list = TaskPage(host.frame(1, items), result: [:], controller: control)
        XCTAssertNil(list.scopedObject("North"))
        XCTAssertFalse(TaskString.scopeTitle("Northern", names: "North"))
        XCTAssertFalse(TaskString.scopeTitle("North (East)", names: "North"))
        XCTAssertTrue(TaskString.scopeTitle("North（13）", names: "North"))
        var criteria = TaskCriteria()
        criteria.scopeType = "folder"
        criteria.scopeTitle = "North"
        let unrelated = [TaskHarness.row("Search all folders", 260), TaskHarness.row("Search channel", 340)]
        let menu = TaskPage(host.frame(2, unrelated), result: [:], controller: control)
        XCTAssertNil(menu.objectSearch(criteria))
    }

    func testOnlyTheMenuReachedFromTheObjectCanSupplyItsOwnScopeNoun() throws {
        let host = try TaskHarness()
        var criteria = TaskCriteria()
        criteria.scopeTitle = "North"
        criteria.scopeType = "workspace"
        let rows = [TaskHarness.row("Search project records", 250, role: "unknown"),
                    TaskHarness.row("Search all projects", 330, role: "unknown")]
        var frame = host.frame(1, rows)
        frame.navigationTitles = ["Project details (3)"]
        let page = TaskPage(frame, result: [:])
        XCTAssertNil(page.objectSearch(criteria))
        XCTAssertEqual(page.objectSearch(criteria, inMenu: true)?.label, rows[0].label)
        var other = host.frame(2, rows + [TaskHarness.row("Search project files", 410, role: "unknown")])
        other.navigationTitles = frame.navigationTitles
        XCTAssertNil(TaskPage(other, result: [:]).objectSearch(criteria, inMenu: true))
    }

    func testSubmittedAndLiveSearchBothRememberAStateDestination() throws {
        for live in [true, false] {
            var plan = try TaskRoute(["queries": ["Cedar"], "target": "Cedar", "live": live])
            plan.criteria.stateDetail = true
            let steps = try plan.compile()
            XCTAssertEqual(steps.first?.submit, !live)
            XCTAssertTrue(steps.last?.stateDetail == true)
        }
    }

    func testRollingNavigationOnlySendsNewVisitsAndKeepsTheOrigin() throws {
        var history = TaskReviewHistory()
        func deliver(_ ids: [String]) throws -> [String] {
            let route: TaskReply = ["beforeSearch": ["title": "Cedar"], "visits": ids.map { ["to": $0] }]
            var context: TaskReply = ["navigationHistory": route]
            try history.update(&context)
            let delta = try XCTUnwrap(context["navigationHistory"] as? TaskReply)
            XCTAssertNotNil(delta["beforeSearch"])
            return try XCTUnwrap(delta["visits"] as? [TaskReply]).compactMap { $0["to"] as? String }
        }
        XCTAssertEqual(try deliver(["o1", "o2"]), ["o1", "o2"])
        XCTAssertEqual(try deliver(["o1", "o2"]), [])
        XCTAssertEqual(try deliver(["o2", "o3"]), ["o3"])
        XCTAssertEqual(try deliver(["o8", "o9"]), ["o8", "o9"])
    }

    func testRequiredSearchKeepsOriginValueAndUsesFreshLocationAfterClosingFilter() throws {
        let host = try TaskHarness()
        let fields: TaskReply = ["queries": ["Cedar"], "route": [], "flags": ["live", "stateDetail", "literalInput"],
                                 "scope": NSNull(), "scan": NSNull(),
                                 "selection": ["target": "Cedar", "qualifiers": [], "first": false,
                                               "resultKind": "named"] as TaskReply]
        let raw = try XCTUnwrap(String(data: try jsonData(fields), encoding: .utf8))
        let plan = try TaskRoute.decode(raw, goal: "Search then open Cedar and read its state", bounds: nil)
        let origin = host.frame(1, [editor(""), TaskHarness.row("Cedar, Active", 180)])
        let hits = host.frame(2, [editor("Cedar"), TaskHarness.row("Cedar, Owners", 104),
                                  small("Close", top: 724, role: "unknown")])
        let restored = host.frame(3, [TaskHarness.row("Cedar, Active", 404, ref: "e14")])
        let detail = host.frame(4, [TaskHarness.row("Cedar", 230, role: "switch", value: "1")])
        host.replies = try [host.reply(origin), host.reply(hits, source: "o1", facts: keys),
                            host.reply(restored, source: "o2", facts: tap),
                            host.reply(detail, source: "o3", facts: tap)]
        let context = try run(host, route: plan)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "tap", "tap"])
        XCTAssertEqual(host.fields[2]["x"] as? CGFloat, 348)
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o3")
        XCTAssertEqual(host.fields.last?["y"] as? CGFloat, 426)
        let history = try XCTUnwrap(context["navigationHistory"] as? TaskReply)
        XCTAssertEqual((history["beforeSearch"] as? TaskReply)?["observation"] as? String, "o1")
    }

    func testNoImplicitDismissalForDirectCommandsOrUnsafeControls() throws {
        let host = try TaskHarness()
        let field = editor("Cedar")
        let hit = TaskHarness.row("Cedar, Visitors", 180)
        for control in [small("Cancel", top: 724, role: "button", xPos: 222),
                        small("Close", top: 140, role: "button"), small("Clear", top: 724, role: "button")] {
            let page = TaskPage(host.frame(1, [field, hit, control]), result: [:])
            XCTAssertNil(page.dismissFilter(whenLookingFor: "Cedar"))
        }
        let toggle = TaskHarness.row("Cedar, Active", 132, role: "switch")
        let page = TaskPage(host.frame(2, [toggle]), result: [:])
        XCTAssertNil(page.stateDestination("Cedar"))
        XCTAssertFalse(try TaskStep(["op": "choose", "text": "Cedar"]).stateDetail)
        XCTAssertFalse(try TaskStep(["op": "select", "text": "o1:e2"], continuous: true).stateDetail)
    }
}

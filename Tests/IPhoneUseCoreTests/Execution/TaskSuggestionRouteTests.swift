import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskSuggestionRouteTests: XCTestCase {
    private func field(focused: Bool) -> TaskElement {
        var item = TaskHarness.row("Search", 55, role: "search_field", value: "North Trail", focused: focused)
        item.identity = "editor"
        return item
    }

    private func entry(suggestion: Bool) -> TaskElement {
        var candidate = TaskHarness.row("north trail", 159, ref: "e2")
        if suggestion {
            candidate.searchCaption = TaskSearchCaption(
                glyph: ScreenRect(CGRect(x: 32, y: 168, width: 23, height: 20)),
                title: ScreenRect(CGRect(x: 66, y: 168, width: 122, height: 20)))
        }
        return candidate
    }

    private func start(_ host: TaskHarness, suggestion: Bool = true) throws -> TaskController {
        let candidate = entry(suggestion: suggestion)
        let focused = field(focused: true)
        host.replies = try [
            host.reply(host.frame(1, [focused])),
            host.reply(host.frame(2, [focused, candidate]), source: "o1", facts: ["keyboardReleaseQueued": true])
        ]
        let control = try TaskController(entry: .delegated, fields: ["goal": "Find the trail distance"])
        control.routeReady = PreparedRoute(stop: {}, prepare: {
            try TaskRoute(["queries": ["North Trail"], "target": "North Trail", "terms": ["Distance"]])
        })
        return control
    }

    func testLiteralChoiceCanOpenVisibleResultAlongsideIdenticalAutocompleteAndItsChild() throws {
        let host = try TaskHarness()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read the trail guide"])
        let suggestion = entry(suggestion: true)
        let child = TaskHarness.row("North Trail", 159, role: "text", ref: "e3")
        let real = TaskHarness.row("North Trail", 410, ref: "e4")
        let rows = [field(focused: true), suggestion, child, real]
        let frame = host.frame(1, rows, lines: [TaskLine(text: child.label, box: child.box)])
        let page = TaskPage(frame, result: [:], controller: controller)
        let step = try TaskStep(["op": "choose", "text": "North Trail", "first": true])
        let chosen = try page.target(step, allowVision: false, resultsOnly: true)
        XCTAssertEqual(chosen?.point.y, real.center.y)
    }

    func testLiteralQueryUsesRealResultsOrReturnsTheOpenEditorToTheSameThread() throws {
        for loaded in [true, false] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let controller = try TaskController(entry: .delegated, fields: ["goal": "Find the trail distance"])
            let rows = [field(focused: true), entry(suggestion: true)]
            let visible = TaskLine(text: "North Trail", box: rows[1].box)
            var blank = TaskHarness.row("Search", 55, role: "search_field", value: "", focused: true)
            blank.identity = "editor"
            let result = TaskHarness.row("North Trail", 330, ref: "e4")
            let next = loaded ? [field(focused: false), result] : rows
            host.replies = try [
                host.reply(host.frame(1, [blank])),
                host.reply(host.frame(2, [field(focused: true)]), source: "o1", facts: ["keyboardReleaseQueued": true]),
                host.reply(host.frame(3, rows, lines: [visible]), source: "o2", facts: ["keyboardReleaseQueued": true]),
                host.reply(host.frame(4, next, lines: [visible]))
            ]
            controller.routeReady = PreparedRoute(stop: {}, prepare: {
                var route = try TaskRoute(["queries": ["North Trail"], "target": "North Trail"])
                route.criteria.literalInput = true
                return route
            })
            if loaded {
                host.replies.append(try host.reply(host.frame(5, [TaskHarness.row("Location", 344)]), source: "o4",
                                                   facts: ["contactReleaseQueued": true]))
            }
            planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer,
                                              sources: [loaded ? "o5" : "o4"])]
            let reply = try host.continuous(controller, planner: planner)
            XCTAssertEqual(reply["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, ["batch-inspect", "type", "press", "observe"] + (loaded ? ["tap"] : []))
            if loaded {
                XCTAssertEqual(host.fields.last?["y"] as? CGFloat, result.center.y)
            } else {
                XCTAssertEqual(planner.contexts.first?["obstacleCode"] as? String, "task_target_missing")
                let hint = planner.contexts.first?["decisionFeedback"] as? String
                XCTAssertTrue(hint?.contains("autocomplete") == true)
            }
        }
    }

    func testAutocompleteIsNotARequiredIntermediateStepEvenForOrdinaryQueries() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try start(host)
        let result = TaskHarness.row("North Trail, Ridge", 350, ref: "e3")
        let rows = [field(focused: false), result]
        host.replies.append(try host.reply(host.frame(3, rows)))
        let detail = host.frame(4, [TaskHarness.row("Distance 20 km", 180, role: "text")])
        host.replies.append(try host.reply(detail, source: "o3", facts: ["contactReleaseQueued": true]))
        planner.decisions = [TaskDecision(steps: [], note: "20 km", outcome: .answer, sources: ["o4"])]
        let reply = try host.continuous(controller, planner: planner)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "press", "observe", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o3")
        XCTAssertEqual(host.fields.last?["y"] as? CGFloat, result.center.y)
        XCTAssertEqual(planner.contexts.count, 1)
    }

    func testLiveResultsAndDirectDetailsNeedNoExtraInput() throws {
        for detailsOnly in [true, false] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let controller = try start(host, suggestion: false)
            let text = TaskHarness.row("Distance 10 km", 190, role: "text", ref: "e3")
            let detail = host.frame(3, detailsOnly ? [text] : [field(focused: false), text])
            host.replies.append(try host.reply(detail, source: "o2", facts: ["contactReleaseQueued": true]))
            planner.decisions = [TaskDecision(steps: [], note: "10 km", outcome: .answer, sources: ["o3"])]
            let reply = try host.continuous(controller, planner: planner)
            XCTAssertEqual(reply["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, ["batch-inspect", "press", "tap"])
            XCTAssertEqual(planner.contexts.count, 1)
        }
    }

    func testAmbiguityInNewResultsReachesOriginalPlannerBeforeDocumentScrolling() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try start(host)
        let rows = [field(focused: false), TaskHarness.row("North Trail West", 215, ref: "e3"),
                    TaskHarness.row("North Trail East", 325, ref: "e4")]
        host.replies.append(try host.reply(host.frame(3, rows)))
        planner.decisions = [TaskDecision(steps: [], note: "Two trails", outcome: .blocked, sources: ["o3"])]
        _ = try host.continuous(controller, planner: planner)
        XCTAssertEqual(host.calls, ["batch-inspect", "press", "observe"])
        XCTAssertEqual(planner.contexts.first?["obstacleCode"] as? String, "task_ambiguous")
        XCTAssertEqual(planner.contexts.first?["readOnly"] as? Bool, false)
    }
}

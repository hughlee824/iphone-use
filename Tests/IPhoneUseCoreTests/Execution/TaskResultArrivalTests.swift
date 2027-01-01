import XCTest
@testable import IPhoneUseCore

final class TaskResultArrivalTests: XCTestCase {
    private func bar(_ query: String, active: Bool = false) -> TaskElement {
        TaskHarness.row("Search", 58, role: "search_field", value: query, focused: active)
    }

    private func task() throws -> TaskController {
        try TaskController(entry: .local, fields: [
            "goal": "Find the guide", "queries": ["path"], "target": "Hill"
        ])
    }

    func testMissingChoiceUsesPopulatedResultEvidenceWithoutPollingAgain() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Find Hill in path"])
        control.routeReady = PreparedRoute(stop: {}, prepare: {
            try TaskRoute(["queries": ["path"], "target": "Hill"])
        })
        let other = TaskHarness.row("No matching results", 250, ref: "e2")
        host.replies = try [
            host.reply(host.frame(1, [bar("path", active: true)])),
            host.reply(host.frame(2, [bar("path"), other]), source: "o1")
        ]
        planner.decisions = [TaskDecision(steps: [], note: "No matching results", outcome: .blocked)]
        let result = try host.continuous(control, planner: planner)
        XCTAssertEqual(result["stopReason"] as? String, "task_target_missing")
        XCTAssertEqual(host.calls, ["batch-inspect", "press"])
        XCTAssertEqual(planner.contexts.first?["observation"] as? String, "o2")
        XCTAssertEqual(control.issued, ["path"])
    }

    func testEmptyPreviewPrefersOneNativeResultReadRegardlessOfOwnership() throws {
        for mode in ["preview", "native", "borrowed", "populated"] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let control = try TaskController(entry: .delegated, fields: ["goal": "Search for path"])
            control.standalone = mode != "borrowed"
            control.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["queries": ["path"]]) })
            let field = bar("path")
            let row = TaskHarness.row("Path guide", 243, ref: "e2")
            var landing = host.frame(2, mode == "populated" ? [field, row] : [field])
            if mode != "native" { landing.preview = "stream" }
            host.replies = try [
                host.reply(host.frame(1, [bar("path", active: true)])),
                host.reply(landing, source: "o1", facts: ["keyboardReleaseQueued": true]),
                host.reply(host.frame(3, [field, row]))
            ]
            planner.decisions = [TaskDecision(steps: [], note: "Found", outcome: .answer)]
            let result = try host.continuous(control, planner: planner)
            XCTAssertEqual(result["ok"] as? Bool, true, mode)
            XCTAssertEqual(host.calls, ["batch-inspect", "press"] + (mode == "populated" ? [] : ["observe"]))
            let usesPreview = ["preview", "borrowed"].contains(mode)
            XCTAssertEqual(host.fields.last?["taskSearchResult"] as? Bool, usesPreview ? true : nil)
            XCTAssertEqual(planner.contexts.first?["submitted"] as? String, "path")
            let evidence = try XCTUnwrap(planner.contexts.first?["searchEvidence"] as? TaskReply)
            XCTAssertEqual(evidence["live"] as? Bool, false)
            XCTAssertEqual(evidence["hint"] as? String, "newTextContainingQuery")
        }
    }

    func testOnlyReadsUntilLateResultsArriveAndUsesNewIdentity() throws {
        let host = try TaskHarness()
        let field = bar("path")
        let target = TaskHarness.row("Hill", 240, ref: "e2")
        let next = [TaskHarness.row("Guide", 150), TaskHarness.row("Distance", 250, ref: "e2")]
        host.replies = try [
            host.reply(host.frame(1, [bar("path", active: true)])),
            host.reply(host.frame(2, [field]), source: "o1"),
            host.reply(host.frame(3, [field])),
            host.reply(host.frame(4, [field, target])),
            host.reply(host.frame(5, next), source: "o4")
        ]
        let result = try host.continuous(task())
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "press", "observe", "observe", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o4")
    }

    func testVisibleQueryCanConfirmASubmitWithoutChoosingAnEditor() throws {
        for conflict in [false, true] {
            let host = try TaskHarness()
            let other = TaskHarness.row("Search", 105, role: "search_field", ref: "e2",
                                        value: conflict ? "different" : "path")
            let lines = [TaskLine(text: "path", box: bar("path").box)]
            let fields = [bar("path"), other]
            host.replies = try [
                host.reply(host.frame(1, [bar("path", active: true)])),
                host.reply(host.frame(2, fields, lines: lines), source: "o1"),
                host.reply(host.frame(3, fields, lines: lines))
            ]
            let local = try TaskController(entry: .local, fields: ["goal": "Find", "queries": ["path"]])
            let result = try host.continuous(local)
            XCTAssertEqual(result["ok"] as? Bool, !conflict)
            XCTAssertEqual(result["inputUnresolved"] as? Bool, conflict)
            XCTAssertEqual(host.calls, ["batch-inspect", "press"] + (conflict ? ["observe"] : []))
        }
    }

    func testQueryAloneReturnsTheFirstNonemptyBodyBeforeHandoff() throws {
        let host = try TaskHarness()
        let field = bar("path")
        let row = TaskHarness.row("No results", 195, ref: "e2")
        host.replies = try [
            host.reply(host.frame(1, [bar("path", active: true)])),
            host.reply(host.frame(2, [field]), source: "o1"),
            host.reply(host.frame(3, [field, row]))
        ]
        let controller = try TaskController(entry: .local, fields: ["goal": "Find", "queries": ["path"]])
        let planner = TaskPlannerStub()
        planner.decisions = [TaskDecision(steps: [], note: "No matches")]
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "press", "observe"])
        XCTAssertEqual((result["completed"] as? [TaskReply])?.first?["observation"] as? String, "o3")
    }

    func testChoosesTheRequestedRowEvenIfTheQueryLabelChanges() throws {
        let host = try TaskHarness()
        let field = bar("path")
        let foreign = [bar("river"), TaskHarness.row("Hill", 340, ref: "e5")]
        host.replies = try [
            host.reply(host.frame(1, [bar("path", active: true)])),
            host.reply(host.frame(2, [field]), source: "o1"),
            host.reply(host.frame(3, [field])),
            host.reply(host.frame(4, foreign)),
            host.reply(host.frame(5), source: "o4", facts: ["contactReleaseQueued": true])
        ]
        let result = try host.continuous(task())
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "press", "observe", "observe", "tap"])
    }

    func testVisibleEmptyMessageIsContentAndNotAPendingTransition() throws {
        let host = try TaskHarness()
        let label = TaskHarness.row("No matching results", 450, ref: "e3")
        var frame = host.frame(1, [bar("path"), label])
        func waiting() -> Bool {
            let page = TaskPage(frame, result: [:]) { _, _ in throw TaskExecution.noFrame }
            return page.waitingForBody(of: "path")
        }
        XCTAssertFalse(waiting())
        frame = host.frame(2, [bar("path", active: true)])
        XCTAssertFalse(waiting())
        frame = host.frame(3, [bar("river")])
        XCTAssertFalse(waiting())
    }
}

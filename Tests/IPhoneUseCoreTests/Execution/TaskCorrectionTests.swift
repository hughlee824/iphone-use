import XCTest
@testable import IPhoneUseCore

final class TaskCorrectionTests: XCTestCase {
    private func inspect(_ route: TaskReply) throws -> TaskController {
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read the library guide"])
        controller.routeReady = PreparedRoute(stop: {}, prepare: {
            var plan = try TaskRoute(route)
            plan.inspectFirst = true
            return plan
        })
        return controller
    }

    private func act(_ operation: TaskReply) throws -> TaskDecision {
        TaskDecision(steps: [try TaskStep(operation, continuous: true)],
                     note: "Inspect", outcome: .act)
    }

    func testCorrectionCanNarrowTheSameTitleWithoutAnExtraObservation() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read the eastern guide"])
        controller.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["target": "Guide"]) })
        let hits = [TaskHarness.row("Guide, west", 180), TaskHarness.row("Guide, east", 360, ref: "e2")]
        let opened = [TaskHarness.row("Paths", 190), TaskHarness.row("Lakes", 375, ref: "e2")]
        host.replies = try [host.reply(host.frame(1, hits)), host.reply(host.frame(2, opened), source: "o1")]
        planner.decisions = [
            try act(["op": "choose", "text": "Guide", "terms": ["east"]]),
            TaskDecision(steps: [], note: "Lakes", outcome: .answer, sources: ["o2"])
        ]
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        XCTAssertEqual(host.fields.last?["y"] as? CGFloat, hits[1].center.y)
        XCTAssertEqual(planner.contexts.count, 2)
    }

    func testFindingTextDoesNotRequireOneTappableTarget() throws {
        let host = try TaskHarness()
        let hits = [TaskHarness.row("Volume", 170), TaskHarness.row("Volume", 310, ref: "e2")]
        host.replies = [try host.reply(host.frame(1, hits))]
        let reply = try host.run([["op": "find", "text": "Volume"]])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect"])
    }

    func testRefreshRetainsTheProposalButDoesNotApproveIt() throws {
        let host = try TaskHarness()
        let controller = try inspect(["route": ["Guides"]])
        let planner = TaskPlannerStub()
        planner.decisions = [
            try TaskDecision(steps: [TaskStep(["op": "refresh"])], note: "",
                             outcome: .act, replace: .insert),
            TaskDecision(steps: [], note: "", outcome: .proceed, sources: ["o2"]),
            TaskDecision(steps: [], note: "Evergreen", outcome: .answer, sources: ["o3"])
        ]
        host.replies = try [
            host.reply(host.frame(1, [TaskHarness.row("Loading", 211)])),
            host.reply(host.frame(2, [TaskHarness.row("Guides", 281)])),
            host.reply(host.frame(3, [TaskHarness.row("Library", 240), TaskHarness.row("Evergreen", 251, ref: "e5")]),
                       source: "o2")
        ]
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "observe", "tap"])
        XCTAssertEqual(host.fields[2]["reference"] as? String, "o2")
        XCTAssertEqual(planner.contexts.compactMap { $0["proposedSteps"] as? [TaskReply] }.map(\.count), [1, 1])
        XCTAssertNotNil(planner.contexts[1]["decisionFeedback"])
        XCTAssertNil(planner.contexts[2]["decisionFeedback"])
    }

    func testPlannerCanSupplyANewQueryOutsideTheOpeningProposal() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try inspect(["queries": ["guide", "atlas"]])
        let bar = TaskHarness.row("Search", 65, role: "search_field", value: "", focused: true)
        planner.decisions = [
            try act(["op": "query", "text": "changed", "submit": false]),
            TaskDecision(steps: [], note: "Catalog", outcome: .answer, sources: ["o2"])
        ]
        host.replies = try [host.reply(host.frame(1, [bar])),
                            host.reply(host.frame(2, [bar]), source: "o1", facts: ["keyboardReleaseQueued": true])]
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type"])
        XCTAssertEqual(host.fields.last?["text"] as? String, "changed")
        XCTAssertTrue(controller.rejectedPlans.isEmpty)
        XCTAssertNil(planner.contexts.last?["decisionFeedback"])
    }

    func testInvalidReferenceAllowsOneNewDecisionWithOnlyCurrentEvidence() throws {
        let host = try TaskHarness()
        let controller = try inspect(["route": ["Guides"]])
        let planner = TaskPlannerStub()
        planner.decisions = [
            try act(["op": "select", "text": "o7:e1"]),
            try act(["op": "select", "text": "o1:e2"]),
            TaskDecision(steps: [], note: "Map", outcome: .answer, sources: ["o2"])
        ]
        host.replies = try [
            host.reply(host.frame(1, [TaskHarness.row("Library", 270, ref: "e2")])),
            host.reply(host.frame(2, [TaskHarness.row("Guide", 120), TaskHarness.row("Map", 330, ref: "e2")]),
                       source: "o1")
        ]
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        XCTAssertTrue(controller.rejectedPlans.isEmpty)
        XCTAssertEqual(planner.contexts[1]["obstacleCode"] as? String, "task_target_missing")
        XCTAssertEqual(planner.images, [Data([1]), Data([1]), Data([2])])
    }

    func testMoreThanOneRepairCanResolveOnTheSameThread() throws {
        for refresh in [false, true] {
            let host = try TaskHarness()
            let controller = try inspect(["route": ["Articles"]])
            let planner = TaskPlannerStub()
            let step = try refresh ? act(["op": "refresh"]) : act(["op": "select", "text": "o1:e9"])
            let last = refresh ? "o3" : "o2"
            planner.decisions = [step, step, TaskDecision(steps: [], note: "Articles", outcome: .answer,
                                                          sources: [last])]
            let missing: TaskReply = [
                "ok": false, "outcome": "not_dispatched", "error": ["code": "node_not_captured"],
                "result": ["sourceObservationID": "o1", "controlAvailable": true, "sessionClosing": false]
            ]
            host.replies = try [host.reply(host.frame(1)), refresh ? host.reply(host.frame(2)) : missing,
                                host.reply(host.frame(refresh ? 3 : 2))]
            let result = try host.continuous(controller, planner: planner)
            XCTAssertEqual(result["ok"] as? Bool, true)
            XCTAssertEqual(host.calls,
                           refresh ? ["batch-inspect", "observe", "observe"] : ["batch-inspect", "tap", "observe"])
            XCTAssertEqual(planner.contexts.count, 3)
            XCTAssertEqual(planner.contexts.last?["observation"] as? String, last)
            if refresh {
                XCTAssertNil(planner.contexts.last?["proposedSteps"], "replace=all clears the prior proposal")
                XCTAssertNil(planner.contexts.last?["decisionFeedback"])
            } else {
                XCTAssertNotNil(planner.contexts.last?["obstacleCode"])
            }
        }
    }

    func testRepairInvalidDecisionsExceptExplicitBlock() throws {
        XCTAssertThrowsError(try TaskReview.decode("{", delivered: ["o1"])) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "task_bad_review")
        }
        let steps = #"[{"op":"invalid"}]"#
        for outcome in ["act", "blocked", "answer", "proceed"] {
            let raw = """
            {"outcome":"\(outcome)","steps":\(steps),"sources":[],"replace":"all","note":"no"}
            """
            XCTAssertThrowsError(try TaskReview.decode(raw, delivered: ["o1"])) { error in
                let code = outcome == "blocked" ? "invalid_task" : "task_bad_review"
                XCTAssertEqual((error as? IPhoneUseError)?.code, code)
            }
        }
    }
}

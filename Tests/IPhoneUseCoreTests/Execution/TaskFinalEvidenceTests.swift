import XCTest
@testable import IPhoneUseCore

final class TaskFinalEvidenceTests: XCTestCase {
    func testFinalActionCanAnswerWithoutAnotherDeviceCall() throws {
        for outcome in [TaskReview.Outcome.answer, .blocked, .act] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let controller = try TaskController(entry: .delegated, fields: ["goal": "Read the distance"])
            controller.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["route": ["Distance"]]) })
            let start = host.frame(1, [TaskHarness.row("Distance", 150)])
            let detail = host.frame(2, [TaskHarness.row("Distance 8 km", 180)])
            let first = try host.reply(start)
            let last = try host.reply(detail, source: "o1", facts: ["contactReleaseQueued": true])
            let steps = outcome == .act ? [try TaskStep(["op": "navigate", "text": "More"])] : []
            planner.decisions = [TaskDecision(steps: steps, note: "8 km", outcome: outcome, sources: ["o2"])]
            host.replies = [first, last]
            let run = try host.execution(controller.plan, planner: planner, evidence: nil, cancelled: { false })
            run.controller = controller
            run.trace = Array(repeating: ["op": "observe"], count: 47)
            let result = run.run(reference: "o1")
            XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
            XCTAssertEqual(run.trace.count, 48)
            XCTAssertEqual(planner.contexts.count, 1)
            XCTAssertEqual(planner.contexts.first?["readOnly"] as? Bool, true)
            XCTAssertEqual(planner.contexts.first?["observation"] as? String, "o2")
            XCTAssertEqual(result["ok"] as? Bool, outcome == .answer)
            XCTAssertEqual(result["stopReason"] as? String, outcome == .answer ? nil : "task_limit")
        }
    }

    func testAnExhaustedReadCanFinishFromTheLastVisualFrameWithoutFetchingAX() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read the summary"])
        controller.standalone = true
        controller.routeReady = PreparedRoute(stop: {}, prepare: {
            try TaskRoute(["reading": "document", "limit": 3])
        })
        var start = host.frame(1)
        start.singlePageList = true
        host.replies = try [host.reply(start),
                            host.reply(host.frame(2), source: "o1", facts: ["contactReleaseQueued": true])]
        let run = try host.execution(controller.plan, planner: planner, evidence: nil, cancelled: { false })
        run.controller = controller
        run.trace = Array(repeating: ["op": "observe"], count: 47)
        planner.decisions = [TaskDecision(steps: [], note: "Read", outcome: .answer, sources: ["o2"])]
        let result = run.run(reference: "o1")
        XCTAssertEqual(host.calls, ["batch-inspect", "swipe"])
        XCTAssertEqual(host.fields.last?["visualReceipt"] as? Bool, true)
        XCTAssertEqual(planner.contexts.first?["observation"] as? String, "o2")
        XCTAssertEqual(planner.contexts.first?["readOnly"] as? Bool, true)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(result["inputUnresolved"] as? Bool, false)
        XCTAssertEqual(result["sources"] as? [String], ["o2"])
    }

    func testFinalRefusalAllowsOnlyAReadOfArchivedEvidence() throws {
        for answer in [true, false] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let controller = try TaskController(entry: .delegated, fields: ["goal": "Report the distance"])
            controller.standalone = true
            controller.routeReady = PreparedRoute(stop: {}, prepare: {
                try TaskRoute(["reading": "document", "limit": 3])
            })
            let page = host.frame(1, [TaskHarness.row("Distance 8 km", 158)])
            let facts: TaskReply = ["sourceObservationID": "o1", "controlAvailable": true, "sessionClosing": false]
            let refusal: TaskReply = ["ok": false, "outcome": "not_dispatched", "result": facts,
                                      "error": ["code": "stale_observation"]]
            host.replies = [try host.reply(page), refusal]
            let run = try host.execution(controller.plan, planner: planner, evidence: nil, cancelled: { false })
            run.controller = controller
            run.trace = Array(repeating: ["op": "observe"], count: 47)
            let next = answer ? [] : [try TaskStep(["op": "navigate", "text": "Distance"])]
            planner.decisions = [TaskDecision(steps: next, note: "8 km", outcome: answer ? .answer : .act,
                                              sources: ["o1"])]
            let result = run.run(reference: "o1")
            XCTAssertEqual(host.calls, ["batch-inspect", "swipe"])
            XCTAssertEqual(run.trace.count, 48)
            XCTAssertEqual(planner.contexts.count, 1)
            var context = try XCTUnwrap(planner.contexts.first)
            XCTAssertEqual(context["archivedOnly"] as? Bool, true)
            XCTAssertEqual(context["readOnly"] as? Bool, true)
            XCTAssertNil(context["observation"])
            XCTAssertNil(context["ax"])
            XCTAssertEqual(try controller.reviewImages(nil, context: &context).map(\.encoded.data), [Data([1])])
            XCTAssertEqual(context["earlierImages"] as? [String], ["o1"])
            XCTAssertNil(context["currentImage"])
            XCTAssertNil(result["observation"])
            XCTAssertNil(controller.decisionFrame)
            XCTAssertEqual(result["ok"] as? Bool, answer)
        }
    }

    func testLastReviewDoesNotOverrideCancellationOrUnresolvedInput() throws {
        for cancel in [true, false] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let run = TaskExecution(session: "test", plan: TaskPlan(goal: "Read", app: nil, delegated: true, steps: []),
                                    evidence: nil, planner: planner, cancelled: { cancel }, request: { _, _ in
                XCTFail("No action expected")
                return [:]
            })
            run.controller = try TaskController(entry: .delegated, fields: ["goal": "Read"])
            let frame = host.frame(1, [TaskHarness.row("Ready", 190)])
            let snapshot = try XCTUnwrap(host.reply(frame)["result"] as? TaskReply)
            run.current = TaskPage(frame, result: snapshot, controller: run.controller)
            run.scope = frame.bundle
            run.trace = Array(repeating: ["op": "observe"], count: 48)
            run.lastInputUnresolved = !cancel
            let result = run.run(reference: "o1")
            XCTAssertEqual(result["stopReason"] as? String, cancel ? "task_cancelled" : "task_limit")
            XCTAssertTrue(planner.contexts.isEmpty)
        }
    }
}

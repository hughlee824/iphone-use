import XCTest
@testable import IPhoneUseCore

final class TaskFinalEvidenceTests: XCTestCase {
    func testLongTaskCanStillActAndAnswerFromItsLastScreen() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Explore the outline"])
        for index in 1...53 {
            let title = "Topic \(index)"
            let page = host.frame(index, [TaskHarness.row(title, 224)], body: UInt8(index))
            host.replies.append(try host.reply(page, source: index == 1 ? nil : "o\(index - 1)",
                                               facts: ["contactReleaseQueued": true]))
            if index <= 52 {
                let next = try TaskStep(["op": "navigate", "text": title])
                planner.decisions.append(TaskDecision(steps: [next], note: "Open", outcome: .act))
            }
        }
        planner.decisions.append(TaskDecision(steps: [], note: "Topic 53", outcome: .answer, sources: ["o53"]))
        let run = try host.execution(controller.plan, planner: planner, evidence: nil, cancelled: { false })
        run.controller = controller
        run.trace = Array(repeating: ["op": "observe"], count: 60)
        let result = run.run(reference: "o1")
        XCTAssertEqual(result["ok"] as? Bool, true, String(describing: result["error"]))
        XCTAssertEqual(result["deviceActions"] as? Int, 52)
        XCTAssertEqual(result["observations"] as? Int, 60)
        XCTAssertEqual(run.completed.count, 52)
        XCTAssertEqual(planner.contexts.count, 53)
        XCTAssertEqual(planner.contexts.last?["readOnly"] as? Bool, false)
        XCTAssertNil(planner.contexts.last?["turnsRemaining"])
        XCTAssertEqual(planner.contexts.last?["observation"] as? String, "o53")
        XCTAssertTrue(planner.closed)
    }

    func testRollingEvidenceKeepsTakingNewPagesAfterBothContextBounds() throws {
        let host = try TaskHarness()
        for length in [8, 320] {
            var memory = TaskEvidence(delegated: true)
            for index in 1...80 {
                let label = String(repeating: "a", count: length) + " row \(index)"
                let frame = host.frame(index, [TaskHarness.row(label, 240)], body: 0)
                memory.collect(TaskPage(frame, result: [:]), vision: nil, terms: [])
            }
            XCTAssertTrue(memory.truncated)
            XCTAssertEqual(memory.pages.first?["observation"] as? String, "o1")
            XCTAssertEqual(memory.pages.last?["observation"] as? String, "o80")
            XCTAssertTrue((memory.pages.last?["lines"] as? [String])?.last?.hasSuffix("row 80") == true)
        }
    }

    func testSingleSwipeSegmentCanFinishFromTheLastVisualFrameWithoutFetchingAX() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read the summary"])
        controller.standalone = true
        controller.routeReady = PreparedRoute(stop: {}, prepare: {
            try TaskRoute(["reading": "document", "limit": 1])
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
        XCTAssertEqual(planner.contexts.first?["readOnly"] as? Bool, false)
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
            let facts: TaskReply = ["sourceObservationID": "o1", "controlAvailable": false, "sessionClosing": false]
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

    func testCancellationOrUnresolvedInputDoesNotPermitArchiveFallback() throws {
        for cancel in [true, false] {
            let planner = TaskPlannerStub()
            let controller = try TaskController(entry: .delegated, fields: ["goal": "Read"])
            controller.standalone = true
            controller.deliveredImages = ["o1"]
            let run = TaskExecution(session: "test", plan: controller.plan, planner: planner,
                                    cancelled: { cancel }, request: { _, _ in throw TaskExecution.noFrame })
            run.controller = controller
            run.trace = [["op": "tap", "outcome": "not_dispatched"]]
            run.lastInputUnresolved = !cancel
            let result = run.run(reference: "o1")
            XCTAssertEqual(result["stopReason"] as? String, cancel ? "task_cancelled" : TaskExecution.noFrame.code)
            XCTAssertTrue(planner.contexts.isEmpty)
        }
    }
}

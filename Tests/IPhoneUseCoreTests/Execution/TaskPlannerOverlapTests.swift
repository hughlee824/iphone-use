import XCTest
@testable import IPhoneUseCore

final class TaskPlannerOverlapTests: XCTestCase {
    private func signal(_ progress: PlannerOutput, turn: String = "a") {
        let params = ["threadId": "t", "turnId": turn, "delta": #"{ "flags":[], "queries":[], "route":["Transi"#]
        progress.receive(["method": "item/agentMessage/delta", "params": params], thread: "t", turn: "a")
    }

    func testProgressOnlyOverlapsTheOpeningReadAndOldTargetsAreNeverUsed() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "View plants", "app": "test.reader"])
        controller.standalone = true
        var options: TaskReply = [:]
        controller.start = try TaskStart(removing: &options)
        var initial = host.frame(1, [TaskHarness.row("Plants", 216)])
        initial.sampledUptime = ProcessInfo.processInfo.systemUptime - 4
        let fresh = host.frame(2, [TaskHarness.row("Plants", 325, ref: "e2")])
        let opened = host.frame(3, [TaskHarness.row("Birch", 148), TaskHarness.row("Maple", 204, ref: "e2")])
        host.replies = try [host.reply(initial), host.reply(fresh), host.reply(opened, source: "o2")]
        let progress = PlannerOutput(), proceed = DispatchSemaphore(value: 0)
        let route = try TaskRoute(["route": ["Plants"]])
        host.onRequest = { [weak host] operation, _ in
            if host?.calls.count == 2 {
                XCTAssertEqual(operation, "observe")
                proceed.signal()
            }
        }
        controller.routeReady = PreparedRoute(stop: { proceed.signal() }, output: progress, prepare: {
            self.signal(progress)
            guard proceed.wait(timeout: .now() + 4) == .success else { throw TaskPlan.invalid }
            return route
        })
        planner.decisions = [TaskDecision(steps: [], note: "Read the list", outcome: .answer)]
        let outcome = try host.continuous(controller, planner: planner, start: nil)
        XCTAssertEqual(outcome["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["observe", "observe", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
        XCTAssertEqual(host.fields.last?["y"] as? CGFloat, 347)
        XCTAssertEqual(controller.initialContext?["refreshDuringIntent"] as? String, "o2")
        XCTAssertEqual(host.fields[1]["taskDecisionFrame"] as? Bool, true)
        XCTAssertNil(host.fields[0]["taskDecisionFrame"])
        XCTAssertNil(host.fields[2]["taskDecisionFrame"])
        let metrics = try XCTUnwrap(controller.plannerTiming.first)
        let elapsed = try XCTUnwrap(metrics["elapsedSeconds"] as? Double)
        let wait = try XCTUnwrap(metrics["waitSeconds"] as? Double)
        let overlap = try XCTUnwrap(metrics["overlapSeconds"] as? Double)
        XCTAssertGreaterThan(overlap, 0)
        XCTAssertEqual(elapsed, wait + overlap, accuracy: 0.00001)
    }

    func testWrongTurnAndFailedTurnsNeverSupplyActionsOrDemandExtraReads() throws {
        let progress = PlannerOutput()
        let job = PreparedRoute(stop: {}, output: progress, prepare: {
            self.signal(progress, turn: "old")
            throw CodexPipe.unavailable
        })
        XCTAssertThrowsError(try job.take(overlap: { XCTFail("Unrelated output") }))
        XCTAssertTrue(job.ready(after: 0))
    }

    func testCompactReviewSchemaAndDecoderShareEveryOperationField() throws {
        let schema = try XCTUnwrap(TaskReview.schema(for: [:])["properties"] as? TaskReply)
        let steps = try XCTUnwrap(schema["steps"] as? TaskReply)
        let item = try XCTUnwrap(steps["items"] as? TaskReply)
        let fields = try XCTUnwrap(item["properties"] as? TaskReply)
        XCTAssertEqual(item["required"] as? [String], ["op", "text", "values"])
        let name = try XCTUnwrap(fields["op"] as? TaskReply)
        XCTAssertEqual(name["enum"] as? [String], TaskStep.Kind.allCases.map(\.rawValue))
        let values = try XCTUnwrap(fields["values"] as? TaskReply)
        let variants = try XCTUnwrap(values["anyOf"] as? [TaskReply])
        let groups = TaskStep.Kind.allCases.map(\.reviewFields)
        let reading: Set<String> = ["direction", "limit", "minimum", "terms", "section", "opening"]
        XCTAssertEqual(TaskStep.Kind.read.reviewFields, reading)
        XCTAssertEqual(variants.compactMap { $0["required"] as? [String] }, groups.filter { !$0.isEmpty }.map {
            $0.sorted()
        })
        let extra = #"{"note":"","steps":[{"op":"navigate","text":"Trees","values":{"x":120,"y":18}}]}"#
        let overlap = #"{"note":"","steps":[{"op":"choose","text":"Trees","first":true,"values":{"first":false}}]}"#
        for raw in [extra, overlap] { XCTAssertThrowsError(try CodexDecision.parse(raw, selection: true)) }
        let good = #"{"note":"","steps":[{"op":"choose","text":"Trees","values":{"first":null,"terms":["Fir"]}}]}"#
        XCTAssertEqual(try CodexDecision.parse(good, selection: true).steps.first?.terms, ["Fir"])
        XCTAssertThrowsError(try CodexDecision.parse(good))
    }

    func testADeferredChoiceIsOneDecisionAndReadOnlyReviewCannotAskForActions() throws {
        var context: TaskReply = ["galleryAfterChoice": 2, "remaining": [TaskReply]()]
        func check(_ expected: Int) throws {
            let fields = try XCTUnwrap(TaskReview.schema(for: context)["properties"] as? TaskReply)
            let steps = try XCTUnwrap(fields["steps"] as? TaskReply)
            XCTAssertEqual(steps["maxItems"] as? Int, expected)
            let outcome = try XCTUnwrap(fields["outcome"] as? TaskReply)
            let options = try XCTUnwrap(outcome["enum"] as? [String])
            XCTAssertEqual(options.contains("act"), expected > 0)
        }
        try check(1)
        context["remaining"] = [["op": "query", "text": "Leaves"]]
        try check(8)
        context["readOnly"] = true
        try check(0)
    }
}

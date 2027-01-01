import XCTest
@testable import IPhoneUseCore

final class TaskProposalTests: XCTestCase {
    func testOldProposalWaitsForCurrentImageBeforeInitialInspection() throws {
        let host = try TaskHarness()
        let planner = TaskPlannerStub()
        let controller = try inspect(["route": ["Trees"]])
        var old = host.frame(1, [TaskHarness.row("Trees", 210)])
        old.sampledUptime = ProcessInfo.processInfo.systemUptime - 5
        let current = host.frame(2, [TaskHarness.row("Trees", 501)])
        let next = host.frame(3, [TaskHarness.row("Oak", 220), TaskHarness.row("Pine", 330, ref: "e2")])
        host.replies = try [host.reply(old), host.reply(current), host.reply(next, source: "o2")]
        planner.decisions = [proceed("o2"), TaskDecision(steps: [], note: "Oak", outcome: .answer, sources: ["o3"])]
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(planner.contexts.first?["observation"] as? String, "o2")
        XCTAssertEqual(planner.images.first, Data([2]))
        XCTAssertEqual(host.calls, ["batch-inspect", "observe", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
    }

    func testIntentCanRepairBeyondEightTurnsAndDoesNotRetryTransport() throws {
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Inspect the page"])
        let job = PreparedRoute(stop: {}, prepare: { throw TaskPlan.invalid })
        var corrections = 0
        let route = try controller.intent(job) {
            corrections += 1
            return PreparedRoute(stop: {}, prepare: { [corrections] in
                guard corrections == 10 else { throw TaskPlan.invalid }
                return try TaskRoute(["route": ["Catalog"]])
            })
        }
        XCTAssertEqual(try route.compile().map(\.text), ["Catalog"])
        XCTAssertEqual(controller.plannerTiming.count, 11)
        let failed = PreparedRoute(stop: {}, prepare: { throw IPhoneUseError("transport", "Closed") })
        XCTAssertThrowsError(try controller.intent(failed) {
            XCTFail("Transport failure must propagate")
            throw TaskPlan.invalid
        })
    }

    func testRepairedIntentStillCompilesAndRetainsScopeReview() throws {
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read an index"])
        let job = PreparedRoute(stop: {}, prepare: { throw TaskPlan.invalid })
        let route = try controller.intent(job) {
            PreparedRoute(stop: {}, prepare: {
                var route = try TaskRoute(["route": ["Catalog"]])
                route.inspectFirst = true
                return route
            })
        }
        XCTAssertTrue(route.inspectFirst)
        XCTAssertEqual(try route.compile().map(\.text), ["Catalog"])
        XCTAssertEqual(controller.plannerTiming.compactMap { $0["phase"] as? String }, ["intent", "correction"])
    }

    private func inspect(_ route: TaskReply) throws -> TaskController {
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read the two Oak rows in a catalog"])
        controller.routeReady = PlannerJob(stop: {}, prepare: {
            var proposed = try TaskRoute(route)
            proposed.inspectFirst = true
            return proposed
        })
        return controller
    }

    private func proceed(_ source: String) -> TaskDecision {
        TaskDecision(steps: [], note: "Scope matches", outcome: .proceed, sources: [source])
    }

    func testInitialDecisionAdmitsAnEntirePlanOnlyOnTheReviewedObservation() throws {
        let host = try TaskHarness()
        let controller = try inspect(["route": ["Trees"], "terms": ["Oak"], "minimum": 2, "limit": 11])
        let planner = TaskPlannerStub()
        planner.decisions = [proceed("o1"),
                             TaskDecision(steps: [], note: "Two rows", outcome: .answer, sources: ["o2"])]
        host.replies = try [
            host.reply(host.frame(1, [TaskHarness.row("Trees", 200)])),
            host.reply(host.frame(2, [TaskHarness.row("Pin Oak", 250), TaskHarness.row("Red Oak", 340, ref: "e2")]),
                       source: "o1")
        ]
        let response = try host.continuous(controller, planner: planner)
        XCTAssertEqual(response["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        let proposed = try XCTUnwrap(planner.contexts.first?["proposedSteps"] as? [TaskReply])
        XCTAssertEqual(proposed.count, 2)
        XCTAssertEqual(proposed.last?["limit"] as? Int, 11)
        XCTAssertEqual(proposed.last?["minimum"] as? Int, 2)
        XCTAssertTrue(controller.proposed.isEmpty)
        XCTAssertNil(planner.contexts.last?["proposedSteps"])
        XCTAssertEqual((response["completed"] as? [TaskReply])?.count, 2)
    }

    func testProceedExecutesTheHeldRouteOnTheCurrentObservation() throws {
        for route: TaskReply in [[:], ["route": ["Trees"]]] {
            let host = try TaskHarness()
            let controller = try inspect(route)
            let planner = TaskPlannerStub()
            planner.decisions = [proceed(route.isEmpty ? "o1" : "o3"),
                                 TaskDecision(steps: [], note: "Review", outcome: route.isEmpty ? .blocked : .answer)]
            host.replies = try [host.reply(host.frame(1, [TaskHarness.row("Trees", 200)])),
                                host.reply(host.frame(2), source: "o1", facts: ["contactReleaseQueued": true])]
            let response = try host.continuous(controller, planner: planner)
            XCTAssertEqual(controller.rejectedPlans, route.isEmpty ? ["proposal"] : [])
            XCTAssertEqual(response["ok"] as? Bool, !route.isEmpty)
            XCTAssertEqual(host.calls, route.isEmpty ? ["batch-inspect"] : ["batch-inspect", "tap"])
            if !route.isEmpty { XCTAssertEqual(host.fields.last?["reference"] as? String, "o1") }
        }
    }

    func testReviewUsesTheSameReadingConditionsAsLocalExecution() throws {
        let read: TaskReply = ["op": "read", "terms": ["Oak"], "minimum": 2, "limit": 11]
        let value: TaskReply = ["outcome": "act", "note": "", "sources": ["o1"], "replace": "all", "steps": [read]]
        let body = try XCTUnwrap(String(data: jsonData(value), encoding: .utf8))
        let step = try XCTUnwrap(TaskReview.parse(body, delivered: ["o1"]).steps.first)
        XCTAssertEqual(step.limit, 11)
        XCTAssertEqual(step.minimum, 2)
        XCTAssertThrowsError(try TaskStep(read))
        let declaration = TaskReview.schema(canProceed: true)
        let schema = try XCTUnwrap(declaration["properties"] as? TaskReply)
        let outcomes = try XCTUnwrap(schema["outcome"] as? TaskReply)
        XCTAssertTrue((outcomes["enum"] as? [String])?.contains("proceed") == true)
        let invalid = #"{"outcome":"proceed","replace":"all","sources":[],"steps":[],"note":""}"#
        XCTAssertThrowsError(try TaskReview.parse(invalid, delivered: ["o1"]))
    }

    func testCompletedPreparationAddsNoWaitToExecution() throws {
        let control = try TaskController(entry: .delegated, fields: ["goal": "Inspect the page"])
        let job = PlannerJob(stop: {}, prepare: { 5 })
        XCTAssertTrue(job.ready(after: 2))
        XCTAssertEqual(try control.take(job, phase: "intent"), 5)
        let timing = try XCTUnwrap(control.plannerTiming.first)
        XCTAssertEqual(timing["phase"] as? String, "intent")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(timing["elapsedSeconds"] as? Double), 0)
        XCTAssertEqual(timing["waitSeconds"] as? Double, 0)
    }
}

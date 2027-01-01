import XCTest
@testable import IPhoneUseCore

final class TaskTimingTests: XCTestCase {
    func testDefaultsAndOverridesTravelThroughBothCodexEntrypoints() throws {
        let delegate = try TaskController(entry: .delegated, fields: ["goal": "Read"])
        XCTAssertEqual(delegate.plan.timing.seconds, 210)
        let local = try TaskController(entry: .local, fields: ["goal": "Read"])
        XCTAssertEqual(local.plan.timing.seconds, 90)
        let fields: TaskReply = ["goal": "Read", "timeoutSeconds": 480.25]
        let custom = try TaskController(entry: .delegated, fields: jsonObject(jsonData(fields)))
        XCTAssertEqual(custom.plan.timing.seconds, 480.25)
        var legacy = fields
        legacy["provider"] = "codex"
        XCTAssertEqual(try TaskPlan(jsonData(legacy)).timing.seconds, 480.25)
        for value: Any in [0, -1.5, false, "10", NSNull(), Double.infinity] {
            let fields: TaskReply = ["goal": "Read", "timeoutSeconds": value]
            XCTAssertThrowsError(try TaskController(entry: .delegated, fields: fields))
        }
    }

    func testFreshSessionIdleTimeCoversTheTaskAndStartupSeesCancellation() throws {
        for seconds in [10.0, 600.25] {
            var cancelled = false
            let input: TaskReply = ["app": "Reader", "goal": "Read", "timeoutSeconds": seconds]
            let task = try TaskController(entry: .delegated, fields: input)
            let session = try task.plan.timing.connect({ idle, stop in
                XCTAssertNil(stop())
                XCTAssertEqual(idle.seconds, max(300, seconds))
                cancelled = true
                XCTAssertEqual(stop()?.code, "task_cancelled")
                return "test"
            }, cancelled: { cancelled })
            XCTAssertEqual(session, "test")
        }
    }

    func testResumeParsesItsClockBeforeConsumingATicket() throws {
        var options: TaskReply = ["ticket": UUID().uuidString, "steps": [["op": "refresh"]], "timeoutSeconds": 0]
        XCTAssertThrowsError(try TaskController(entry: .resume, fields: options) { _ in
            XCTFail("Must not consume the ticket for invalid JSON")
            return [:]
        })
        options["timeoutSeconds"] = 440
        let controller = try TaskController(entry: .resume, fields: options) { _ in
            ["remaining": [], "operations": 60, "revisions": 17, "goal": "Explore"]
        }
        XCTAssertEqual(controller.plan.timing.seconds, 440)
    }

    func testCancellationBeforeStartingDoesNotConnectOrConsumeAPlan() throws {
        let data = try jsonData(["goal": "Read"])
        XCTAssertThrowsError(try SessionClient.delegate(data: data, evidence: nil, cancelled: { true }, connect: {
            XCTFail("Cancelled before connection")
            return "unused"
        })) { error in
            XCTAssertEqual((error as? IPhoneUseError)?.code, "task_cancelled")
        }
    }

    func testTimeoutStartsBeforeTheFirstDeviceRequestAndReachesPlannerWait() throws {
        var now = 2.0
        let timing = TaskTiming(seconds: 13) { now }
        let interrupt = timing.interrupt { false }
        let planner = TaskPlannerStub()
        let plan = TaskPlan(goal: "Read", app: nil, delegated: true, steps: [], timing: timing)
        XCTAssertFalse(interrupt())
        now += 13
        XCTAssertTrue(interrupt())
        let run = TaskExecution(session: "test", plan: plan, planner: planner) { _, _ in
            XCTFail("An expired task cannot acquire observations")
            return [:]
        }
        XCTAssertEqual(run.run(reference: nil)["stopReason"] as? String, "task_timeout")
        XCTAssertTrue(planner.closed)
    }

    func testPlannerCancellationAndTimeoutDiscardALateDecisionWithoutAnyInput() throws {
        for cancel in [true, false] {
            var now = 10.0
            var cancelled = false
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let timing = TaskTiming(seconds: 35) { now }
            let interrupt = timing.interrupt { cancelled }
            let plan = TaskPlan(goal: "Explore", app: nil, delegated: true, steps: [], timing: timing)
            let run = try host.execution(plan, planner: planner, evidence: nil, cancelled: { cancelled })
            run.controller = try TaskController(entry: .delegated, fields: ["goal": "Explore"])
            host.replies = [try host.reply(host.frame(1, [TaskHarness.row("River", 320)]))]
            planner.onDecision = {
                XCTAssertFalse(interrupt())
                if cancel { cancelled = true } else { now += 36 }
                XCTAssertTrue(interrupt())
            }
            let step = try TaskStep(["op": "navigate", "text": "River"])
            planner.decisions = [TaskDecision(steps: [step], note: "open it", outcome: .act)]
            let report = run.run(reference: "o1")
            XCTAssertEqual(report["stopReason"] as? String, cancel ? "task_cancelled" : "task_timeout")
            XCTAssertEqual(host.calls, ["batch-inspect"])
            XCTAssertTrue(planner.closed)
        }
    }

    func testLongReadOnlyRoutesReachTheExecutorAcrossAllEntrypoints() throws {
        let labels = (1...32).map { "Chapter \($0)" }
        let steps = labels.map { ["op": "navigate", "text": $0] }
        XCTAssertEqual(try TaskPlan(jsonData(["goal": "Read", "steps": steps])).steps.count, labels.count)
        let route = try TaskRoute(["route": labels, "queries": labels])
        XCTAssertEqual(try route.compile().count, labels.count * 2)
        let change = try TaskCorrection(["ticket": UUID().uuidString, "steps": steps])
        XCTAssertEqual(try change.applying(to: ["remaining": []]).count, labels.count)
    }

    func testLongPrivatePlanAndContinuationHaveNoTaskWideStepOrRevisionCap() throws {
        let steps = Array(repeating: ["op": "navigate", "text": "Chapter"], count: 21)
        let data = try jsonData(["steps": steps, "note": "Plan"])
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        let plan = try CodexDecision.parse(json, selection: true)
        XCTAssertEqual(plan.steps.count, steps.count)
        let fields: TaskReply = ["ticket": UUID().uuidString, "steps": [["op": "refresh"]], "replace": "insert"]
        let resume = try TaskController(entry: .resume, fields: fields) { _ in
            ["remaining": steps, "operations": 65, "revisions": 12, "goal": "Read"]
        }
        XCTAssertEqual(resume.revisions, 13)
        XCTAssertEqual(resume.plan.steps.count, 22)
    }
}

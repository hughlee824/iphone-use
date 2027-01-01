import XCTest
@testable import IPhoneUseCore

final class TaskVisualChoiceTests: XCTestCase {
    private func controls(_ host: TaskHarness) throws -> (TaskController, TaskExecution) {
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Inspect a photo"])
        controller.standalone = true
        let run = try host.execution(controller.plan, planner: nil, evidence: nil, cancelled: { false })
        run.controller = controller
        var frame = host.frame(1)
        frame.partial = true
        frame.visualReview = true
        let page = TaskPage(frame, result: ["screenshot": host.folder.appendingPathComponent("o1").path],
                            controller: controller)
        run.current = page
        run.scope = frame.bundle
        return (controller, run)
    }

    func testVisualReviewIsLimitedToReleasedSearchReturn() throws {
        func policy(_ task: Bool, sent: Bool = true, adaptive: Bool = true) throws -> KeyboardObservationPolicy {
            let action = try DeviceAction(operation: "press", request: [
                "reference": "o4", "key": "return", "searchSubmission": true, "expectedText": "flowers",
                "taskSearchReturn": task, "includeTaskFrame": true, "taskVisualChoice": true
            ], allowScreenText: true)
            let plan = ActionObservationPlan(operation: "press", action: action,
                facts: ["keyboardReleaseQueued": sent, "transportStatus": "sent"],
                preview: nil, source: nil, options: nil, standard: true, editor: nil)
            return plan.keyboardPolicy(adaptive: adaptive)
        }
        XCTAssertEqual(try policy(true).demand, .visualReview)
        XCTAssertEqual(try policy(false).demand, .full)
        XCTAssertEqual(try policy(true, sent: false).demand, .full)
        XCTAssertEqual(try policy(true, adaptive: false).demand, .full)
    }

    func testOnlyASemanticChoiceSkipsEarlyControlEnumeration() throws {
        let host = try TaskHarness()
        let (controller, run) = try controls(host)
        let query = try TaskStep(["op": "query", "text": "flowers"])
        let another = try TaskStep(["op": "query", "text": "trees"])
        var choice = try TaskStep(["op": "choose", "text": "flowers", "first": true])
        run.pending = [query, choice]
        XCTAssertEqual(run.resultView(after: query), .controls)
        choice.resultKind = .article
        run.pending = [query, choice]
        XCTAssertEqual(run.resultView(after: query), .choice(run.lease))
        controller.criteria.kind = .images
        run.pending = [query, another, choice]
        XCTAssertNil(run.resultView(after: query))
        run.pending = [query]
        XCTAssertEqual(run.resultView(after: query), .choice(run.lease))
        controller.criteria.scopeTitle = "Private collection"
        XCTAssertNil(run.resultView(after: query))
        controller.criteria.scopeTitle = nil
        controller.standalone = false
        XCTAssertNil(run.resultView(after: query))
    }

    func testFirstVisualOperationStartsOneParallelReadButCannotSendInput() throws {
        let host = try TaskHarness()
        let (controller, run) = try controls(host)
        let page = try XCTUnwrap(run.current)
        let row = TaskHarness.row("Acacia", 305)
        host.replies = [try host.reply(host.frame(2, [row]))]
        let progress = PlannerOutput(review: true, visualChoice: true)
        let started = DispatchSemaphore(value: 0)
        host.onRequest = { operation, _ in
            XCTAssertEqual(operation, "observe")
            started.signal()
        }
        let job = PlannerJob<TaskDecision>(stop: { started.signal() }, output: progress, prepare: {
            for token in [#"{ "outcome": "act", "steps": [{"item":2,"o"#, #"p":"cho"#, #"ose","text":""#] {
                XCTAssertFalse(progress.signalled)
                let params = ["threadId": "t", "turnId": "a", "delta": token]
                progress.receive(["method": "item/agentMessage/delta", "params": params], thread: "t", turn: "a")
            }
            guard started.wait(timeout: .now() + 3) == .success else { throw TaskPlan.invalid }
            return try TaskDecision(steps: [TaskStep(["op": "choose", "text": "Acacia"])], note: "")
        })
        let decision = try run.joinReview(job, on: page, controller: controller, phase: "review", readOnly: false)
        XCTAssertNotNil(progress.firstDelta)
        XCTAssertEqual(decision.steps.first?.text, "Acacia")
        XCTAssertNil(host.fields.first?["taskPointDecision"])
        XCTAssertEqual(host.calls, ["observe"])
        XCTAssertEqual(run.current?.frame.observation, "o2")
        XCTAssertNotNil(controller.plannerTiming.first?["observerOverlapSeconds"])
        XCTAssertThrowsError(try run.validate(page))
    }

    func testCompletedPointWithoutHintOnlyNeedsCurrentStructureAndPixels() throws {
        let host = try TaskHarness()
        let (controller, run) = try controls(host)
        let page = try XCTUnwrap(run.current)
        host.replies = [try host.reply(host.frame(2))]
        let step = try TaskStep(["op": "point", "x": 132, "y": 258, "text": "Birch"],
                                continuous: true)
        let job = PlannerJob<TaskDecision>(stop: {}, prepare: {
            TaskDecision(steps: [step], note: "", outcome: .act, sources: ["o1"])
        })
        XCTAssertTrue(job.ready(after: 3))
        _ = try run.joinReview(job, on: page, controller: controller, phase: "review", readOnly: false)
        XCTAssertEqual(host.calls, ["observe"])
        XCTAssertEqual(host.fields.first?["taskPointDecision"] as? Bool, true)
        XCTAssertEqual(run.current?.frame.observation, "o2")
    }

    func testCompletedNamedChoiceOverridesPointHintBeforeAnyInput() throws {
        let host = try TaskHarness()
        let (controller, run) = try controls(host)
        let page = try XCTUnwrap(run.current)
        host.replies = try [host.reply(host.frame(2)), host.reply(host.frame(3, [TaskHarness.row("Birch", 286)]))]
        let started = DispatchSemaphore(value: 0)
        host.onRequest = { _, _ in started.signal() }
        let output = PlannerOutput(review: true, visualChoice: true)
        let job = PlannerJob<TaskDecision>(stop: { started.signal() }, output: output, prepare: {
            for chunk in [#"{"outcome":"act","steps":[{"item":1,"op":"po"#, #"int""#] {
                let params = ["threadId": "t", "turnId": "a", "delta": chunk]
                output.receive(["method": "item/agentMessage/delta", "params": params], thread: "t", turn: "a")
            }
            guard started.wait(timeout: .now() + 3) == .success else { throw TaskPlan.invalid }
            return try TaskDecision(steps: [TaskStep(["op": "choose", "text": "Birch"])], note: "")
        })
        _ = try run.joinReview(job, on: page, controller: controller, phase: "review", readOnly: false)
        XCTAssertEqual(host.calls, ["observe", "observe"])
        XCTAssertEqual(host.fields.first?["taskPointDecision"] as? Bool, true)
        XCTAssertNil(host.fields.last?["taskPointDecision"])
        XCTAssertEqual(run.current?.frame.observation, "o3")
    }

    func testFastDecisionGetsFreshControlsAndOnlyReadIsRetried() throws {
        let host = try TaskHarness()
        let (controller, run) = try controls(host)
        let page = try XCTUnwrap(run.current)
        let row = TaskHarness.row("Birch", 286)
        host.replies = [["ok": false], try host.reply(host.frame(2, [row]))]
        let progress = PlannerOutput(review: true, visualChoice: true)
        let job = PlannerJob<TaskDecision>(stop: {}, output: progress, prepare: {
            try TaskDecision(steps: [TaskStep(["op": "choose", "text": "Birch"])], note: "")
        })
        XCTAssertTrue(job.ready(after: 3))
        let decision = try run.joinReview(job, on: page, controller: controller, phase: "review", readOnly: false)
        let fresh = try XCTUnwrap(run.current)
        XCTAssertEqual(host.calls, ["observe", "observe"])
        XCTAssertEqual(fresh.frame.observation, "o2")
        XCTAssertEqual(try fresh.target(XCTUnwrap(decision.steps.first))?.point.y, 308)
        XCTAssertThrowsError(try run.validate(page))
    }

    func testFailedPlannerAndReadOnlyAnswerNeedNoControls() throws {
        let host = try TaskHarness()
        let (controller, run) = try controls(host)
        let page = try XCTUnwrap(run.current)
        let output = PlannerOutput(review: true, visualChoice: true)
        let job = PlannerJob<TaskDecision>(stop: {}, output: output, prepare: {
            throw CodexPipe.unavailable
        })
        XCTAssertThrowsError(try run.joinReview(job, on: page, controller: controller,
                                                phase: "review", readOnly: false))
        let answer = PlannerJob<TaskDecision>(stop: {}, output: PlannerOutput(review: true), prepare: {
            TaskDecision(steps: [], note: "Inspected", outcome: .answer)
        })
        _ = try run.joinReview(answer, on: page, controller: controller, phase: "review", readOnly: true)
        XCTAssertTrue(host.calls.isEmpty)
    }

    func testChoiceUsesImageThenResolvesAgainstANewerRowWithoutReplayingTheSearch() throws {
        try runVisualSelection(pixelsOnly: true)
        try runVisualSelection(pixelsOnly: false)
    }

    private func runVisualSelection(pixelsOnly: Bool) throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Search for first cactus photo"])
        control.standalone = true
        control.routeReady = PreparedRoute(stop: {}, prepare: {
            var route = try TaskRoute(["queries": ["cactus"], "first": true, "target": "cactus"])
            route.criteria.kind = .article
            return route
        })
        var field = TaskHarness.row("Search", 58, role: "search_field", value: "cactus", focused: true)
        field.identity = "editor"
        var landing = host.frame(2)
        landing.partial = true
        landing.visualReview = true
        let row = TaskHarness.row("Desert flowers", 254)
        let detail = TaskHarness.row("Petals", 240)
        host.replies = try [host.reply(host.frame(1, [field])),
                            host.reply(landing, source: "o1", facts: ["keyboardReleaseQueued": true]),
                            host.reply(host.frame(3, [row])),
                            host.reply(host.frame(4, [detail]), source: "o3", facts: ["contactReleaseQueued": true])]
        host.onRequest = { [unowned host] operation, fields in
            guard operation == "press", pixelsOnly else { return }
            var image = host.replies[0]["taskFrame"] as? TaskReply ?? [:]
            XCTAssertNotNil(fields["taskReviewLease"])
            image["visualLease"] = fields["taskReviewLease"]
            image["bundle"] = nil
            host.replies[0]["taskFrame"] = image
        }
        let choose = try TaskStep(["op": "choose", "text": "Desert flowers"])
        planner.decisions = [TaskDecision(steps: [choose], note: "", outcome: .act, replace: .first),
                             TaskDecision(steps: [], note: "Petals", outcome: .answer, sources: ["o4"])]
        let result = try host.continuous(control, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "press", "observe", "tap"])
        XCTAssertEqual(host.fields.first(where: { $0["key"] != nil })?["taskVisualChoice"] as? Bool, true)
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o3")
        XCTAssertEqual(planner.images.first, Data([2]))
        XCTAssertEqual(planner.contexts.first?["observation"] as? String, "o2")
        XCTAssertNil(planner.contexts.first?["obstacle"])
        XCTAssertEqual(control.issued, ["cactus"])
    }
}

extension TaskVisualChoiceTests {
    func testLoadingReviewPreservesSelectionBeforeReadingAndBindsOnlyLiveControls() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read a field guide"])
        control.standalone = true
        control.routeReady = PreparedRoute(stop: {}, prepare: {
            var route = try TaskRoute(["queries": ["trees"], "target": "trees", "first": true,
                                       "terms": ["canopy"], "reading": "document", "limit": 2])
            route.criteria.kind = .article
            return route
        })
        var field = TaskHarness.row("Search", 58, role: "search_field", value: "trees", focused: true)
        field.identity = "editor"
        let title = TaskHarness.row("Native trees", 317)
        let body = TaskHarness.row("Broad canopy", 240)
        host.replies = try [
            host.reply(host.frame(1, [field])),
            host.reply(host.frame(2), source: "o1", facts: ["keyboardReleaseQueued": true]),
            host.reply(host.frame(3)), host.reply(host.frame(4, [title])),
            host.reply(host.frame(5, [body]), source: "o4", facts: ["contactReleaseQueued": true])
        ]
        host.onRequest = { [unowned host] _, fields in
            guard let lease = fields["taskReviewLease"] as? String else { return }
            var image = host.replies[0]["taskFrame"] as? TaskReply ?? [:]
            image["visualReview"] = true
            image["visualLease"] = lease
            image["bundle"] = nil
            host.replies[0]["taskFrame"] = image
        }
        let refresh = try TaskStep(["op": "refresh"], continuous: true)
        let choose = try TaskStep(["op": "choose", "text": "Native trees"])
        planner.decisions = [TaskDecision(steps: [refresh], note: "", outcome: .act, replace: .insert),
                             TaskDecision(steps: [choose], note: "", outcome: .act, replace: .first),
                             TaskDecision(steps: [], note: "Broad", outcome: .answer, sources: ["o5"])]
        let result = try host.continuous(control, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "press", "observe", "observe", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o4")
        XCTAssertEqual(host.fields.compactMap { $0["reviewObservation"] as? String }, ["o2"])
        let plans = planner.contexts.prefix(2).compactMap { $0["remaining"] as? [TaskReply] }
        XCTAssertEqual(plans.map { $0.compactMap { $0["op"] as? String } }, [["choose", "read"], ["choose", "read"]])
        XCTAssertTrue(planner.contexts.allSatisfy { $0["obstacle"] == nil })
    }
}

extension TaskVisualChoiceTests {
    func testLoadingImageDoesNotStartAnAXReadOrPreemptRefresh() throws {
        let host = try TaskHarness()
        let (control, run) = try controls(host)
        let source = try XCTUnwrap(run.current).frame
        var image = TaskFrame(observation: source.observation, screen: source.screen,
                              display: source.display, bundle: nil, digest: source.digest, elements: [])
        image.visualLease = run.lease
        image.visualReview = true
        let page = TaskPage(image, result: [:], controller: control)
        run.current = page
        let refresh = try TaskStep(["op": "refresh"], continuous: true)
        run.pending = [refresh]
        let output = PlannerOutput(review: true, visualChoice: true)
        let job = PlannerJob<TaskDecision>(stop: {}, output: output, prepare: {
            for chunk in [#"{"note":"loading","#, #""outcome":"act","steps":[{"op":"ref"#, #"resh"}]}"#] {
                let params = ["threadId": "t", "turnId": "a", "delta": chunk]
                output.receive(["method": "item/agentMessage/delta", "params": params], thread: "t", turn: "a")
            }
            return TaskDecision(steps: [refresh], note: "loading", outcome: .act)
        })
        _ = try run.joinReview(job, on: page, controller: control, phase: "review", readOnly: false)
        XCTAssertFalse(output.signalled)
        XCTAssertTrue(host.calls.isEmpty)
        var updated = host.frame(2)
        updated.visualLease = run.lease
        updated.visualReview = true
        host.replies = [try host.reply(updated)]
        let fresh = try run.execute(refresh, on: page)
        XCTAssertEqual(fresh.frame.observation, "o2")
        XCTAssertTrue(fresh.frame.visual)
        XCTAssertEqual(host.calls, ["observe"])
        XCTAssertNil(host.fields.first?["taskDecisionFrame"])
        XCTAssertEqual(host.fields.first?["reviewObservation"] as? String, "o1")
        XCTAssertEqual(host.fields.first?["taskReviewLease"] as? String, run.lease)
    }

    func testSpinnersAndSolidBackgroundsOnlySuggestOneMorePicture() {
        var body = Data(repeating: 42, count: 72 * 120 * 3)
        XCTAssertTrue(TaskVision.unpaintedResult(in: body))
        XCTAssertFalse(TaskVision.headerWithoutBody(in: body))
        body.replaceSubrange(30..<360, with: Data(repeating: 200, count: 330))
        for pixel in 0..<8 { body[body.count / 2 + pixel * 18] = 90 }
        XCTAssertTrue(TaskVision.headerWithoutBody(in: body))
        XCTAssertTrue(TaskVision.unpaintedResult(in: body))
        body.replaceSubrange(17_000..<17_300, with: Data(repeating: 180, count: 300))
        XCTAssertFalse(TaskVision.unpaintedResult(in: body))
        XCTAssertFalse(TaskVision.headerWithoutBody(in: body))
    }
}

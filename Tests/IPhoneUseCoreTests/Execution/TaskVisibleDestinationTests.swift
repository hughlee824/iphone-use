import XCTest
@testable import IPhoneUseCore

final class TaskVisibleDestinationTests: XCTestCase {
    private let titleText = "Cedar"
    private var row: TaskElement {
        TaskHarness.row("Cedar, regional library", 204, role: "unknown", ref: "e2")
    }

    private func field(_ focused: Bool = true) -> TaskElement {
        var input = TaskHarness.row("Search", 60, role: "text_field", value: "", focused: focused)
        input.identity = "field"
        return input
    }

    private func plan() throws -> TaskRoute {
        var plan = try TaskRoute(["queries": [titleText], "target": titleText, "qualifiers": ["regional"],
                                  "live": true])
        plan.lookupIfMissing = true
        return plan
    }

    private func run(_ host: TaskHarness, route: TaskRoute, planner: TaskPlannerStub) throws -> TaskReply {
        let control = try TaskController(entry: .delegated, fields: ["goal": "Open the regional library " + titleText])
        control.routeReady = PreparedRoute(stop: {}, prepare: { route })
        planner.decisions = [TaskDecision(steps: [], note: "Read", outcome: .answer)]
        return try host.continuous(control, planner: planner)
    }

    func testVisibleQualifiedChoiceSkipsOnlyLookupAndUsesLiveRow() throws {
        for source in ["initial", "entry", "focus"] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let other = TaskHarness.row("Cedarville, regional library", 148, ref: "e3")
            let arriving = source == "initial" ? 1 : 2
            let current = host.frame(arriving, [field(), row, other])
            let facts: TaskReply = ["contactReleaseQueued": true]
            if arriving == 1 {
                host.replies = try [host.reply(current)]
            } else {
                let entry = source == "focus" ? field(false) : TaskHarness.row("Search", 48, role: "button")
                host.replies = try [host.reply(host.frame(1, [entry])), host.reply(current, source: "o1", facts: facts)]
            }
            let destination = host.frame(arriving + 1, [TaskHarness.row("Hours", 208)])
            host.replies.append(try host.reply(destination, source: current.observation, facts: facts))
            let result = try run(host, route: plan(), planner: planner)
            XCTAssertEqual(result["ok"] as? Bool, true, source)
            XCTAssertEqual(host.calls, ["batch-inspect"] + Array(repeating: "tap", count: arriving), source)
            XCTAssertEqual(host.fields.last?["reference"] as? String, current.observation, source)
            XCTAssertEqual(host.fields.last?["y"] as? CGFloat, row.center.y, source)
            let steps = try XCTUnwrap(result["completed"] as? [TaskReply])
            XCTAssertEqual(steps.compactMap { ($0["step"] as? TaskReply)?["op"] as? String }, ["choose"])
            XCTAssertNil(planner.contexts.last?["submitted"])
            XCTAssertEqual(planner.contexts.last?["remainingQueries"] as? [String], [])
        }
    }

    func testAmbiguityHistoryAndNearMatchesLeaveTypingAvailable() throws {
        var disabled = row
        disabled.disabled = true
        for rows in [
            [row, TaskHarness.row(row.label, 306, ref: "e3")],
            [TaskHarness.row("Cedar", 186, role: "text", ref: "e2")],
            [TaskHarness.row("Cedar, nonregional library", 115, ref: "e2")],
            [TaskHarness.row("Cedarville, regional", 182, ref: "e2")],
            [TaskHarness.row(row.label, 194, role: "key", ref: "e2")],
            [disabled]
        ] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let page = host.frame(1, [field()] + rows)
            var refusal = try host.reply(host.frame(2, [field()]), source: "o1")
            refusal["outcome"] = "not_dispatched"
            refusal["result"] = ["sourceObservationID": "o1", "rejectedObservationID": "o2"]
            host.replies = try [host.reply(page), refusal, host.reply(host.frame(2, [field()]))]
            _ = try run(host, route: plan(), planner: planner)
            XCTAssertEqual(host.calls.prefix(2), ["batch-inspect", "type"])
            XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, [titleText])
        }
    }

    func testCurrentVisualTitleCanSupplyMissingRowsWithoutReadingAgain() throws {
        let host = try TaskHarness()
        let line = TaskLine(text: row.label, box: row.box)
        let frame = host.frame(1, [field()], lines: [line])
        let control = try TaskController(entry: .delegated, fields: ["goal": titleText])
        let result = try XCTUnwrap(host.reply(frame)["result"] as? TaskReply)
        let page = TaskPage(frame, result: result, controller: control, reader: { bytes, _ in
            host.reads += 1
            return try XCTUnwrap(host.images[bytes])
        })
        let choice = try XCTUnwrap(plan().compile().last)
        XCTAssertNil(page.shortcut(to: choice))
        XCTAssertEqual(host.reads, 0)
        _ = try page.vision()
        let hit = try XCTUnwrap(page.shortcut(to: choice)?.destination?.target)
        XCTAssertEqual(hit.source, "ocr")
        XCTAssertEqual(hit.point, row.center)
        XCTAssertEqual(host.reads, 1)
    }

    func testBareKeywordInEditorOrKeyboardIsNotAListDestination() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": titleText])
        let choice = try TaskStep(["op": "choose", "text": titleText])
        let title = TaskHarness.row(titleText, 186, ref: "e2")
        var initial = host.frame(1, [field(), title])
        initial.inputKeyboard = SystemKeyboard(pinyin: true, choices: [])
        let lookup = TaskPage(initial, result: [:], controller: control)
        XCTAssertNil(lookup.shortcut(to: choice))
        let list = TaskPage(host.frame(2, [title]), result: [:], controller: control)
        XCTAssertNotNil(list.shortcut(to: choice))
        var keys = host.frame(3, [field(), row])
        keys.inputKeyboard = SystemKeyboard(pinyin: true, choices: [], grid: row.rect)
        XCTAssertNil(TaskPage(keys, result: [:], controller: control).shortcut(to: choice))
    }

    func testAnExactRowDoesNotReplaceExplicitOrScopedSearchOrRanking() throws {
        let route = try plan()
        let queue = try route.compile()
        let local = try TaskController(entry: .local, fields: ["goal": titleText])
        local.originalQueries = [titleText]
        XCTAssertNil(local.lookupChoice(for: queue[0], pending: queue))
        let control = try TaskController(entry: .delegated, fields: ["goal": titleText])
        control.originalQueries = [titleText]
        XCTAssertNotNil(control.lookupChoice(for: queue[0], pending: queue))
        var direct = queue[0]
        direct.lookupIfMissing = false
        XCTAssertNil(control.lookupChoice(for: direct, pending: [direct, queue[1]]))
        var ranked = queue
        ranked[1].resultKind = .article
        XCTAssertNil(control.lookupChoice(for: queue[0], pending: ranked))
        let first = try TaskStep(["op": "choose", "text": titleText, "first": true])
        XCTAssertNil(control.lookupChoice(for: queue[0], pending: [queue[0], first]))
        let rewrite = try TaskStep(["op": "query", "text": titleText, "before": "tree"])
        XCTAssertNil(control.lookupChoice(for: rewrite, pending: [rewrite, queue[1]]))
        control.criteria.scopeTitle = "Library"
        XCTAssertNil(control.lookupChoice(for: queue[0], pending: queue))
        control.criteria.scopeTitle = nil
        control.criteria.literalInput = true
        XCTAssertNil(control.lookupChoice(for: queue[0], pending: queue))
        control.criteria.literalInput = false
        control.originalQueries = ["Tree", titleText]
        XCTAssertNil(control.lookupChoice(for: queue[0], pending: queue))
    }
}

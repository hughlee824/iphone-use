import XCTest
@testable import IPhoneUseCore

final class TaskInputGoalTests: XCTestCase {
    private static func route(_ purposes: [String]) throws -> TaskRoute {
        let goals = purposes.enumerated().map { index, purpose -> TaskReply in
            ["text": index == 1 && purpose == "refine" ? "green oak" : "oak",
             "purpose": purpose, "target": index == 0 ? "Destination" : NSNull()]
        }
        let raw: TaskReply = ["queries": goals, "route": [], "flags": [],
                              "scope": NSNull(), "selection": NSNull(), "scan": NSNull()]
        return try TaskRoute.decode(XCTUnwrap(String(data: jsonData(raw), encoding: .utf8)),
                                    goal: "Compare oak, green oak and oak", bounds: nil)
    }

    func testOnlySameDestinationRefinesInPlace() throws {
        let intent = try Self.route(["search", "refine", "separate", "open"])
        var steps = try intent.compile()
        XCTAssertEqual(steps.map(\.before), [nil, "oak", nil, nil])
        XCTAssertEqual(steps.map { $0.value["input"] as? Int }, [1, 2, 3, 4])
        var history = TaskInputHistory(), context = TaskReply()
        let host = try TaskHarness()
        history.prepare(intent.inputGoals, steps: &steps, on: TaskPage(host.frame(1), result: [:]))
        history.describe(in: &context)
        XCTAssertEqual(steps.map(\.text), ["oak", "green oak"])
        XCTAssertEqual(context["planNextDestination"] as? Int, 3)
        let goals = try XCTUnwrap(context["inputGoals"] as? [TaskReply])
        XCTAssertEqual(goals.compactMap { $0["id"] as? Int }, [1, 2, 3, 4])
        XCTAssertEqual(goals.compactMap { $0["text"] as? String }, ["oak", "green oak", "oak", "oak"])
        XCTAssertEqual(goals.first?["target"] as? String, "Destination")
        XCTAssertNil(history.goal(0))
        XCTAssertNil(history.goal(5))
        XCTAssertEqual(history.goal(3)?.purpose, .separate)
    }

    func testSeparateFirstEntryNeedsAnOpeningChoiceAndLocalQueriesKeepTheirContract() throws {
        let intent = try Self.route(["separate", "filter"])
        var prepared = try intent.compile()
        XCTAssertFalse(try XCTUnwrap(prepared.last).submit)
        var history = TaskInputHistory()
        let host = try TaskHarness()
        let page = TaskPage(host.frame(1), result: [:])
        history.prepare(intent.inputGoals, steps: &prepared, on: page)
        XCTAssertTrue(prepared.isEmpty)
        let local = try TaskRoute(["queries": ["oak", "oak"], "before": "old"])
        var steps = try local.compile()
        var other = TaskInputHistory()
        other.prepare(local.inputGoals, steps: &steps, on: page)
        XCTAssertEqual(steps.map(\.before), ["old", "oak"])
        XCTAssertNil(steps.last?.value["input"])
    }

    func testEntryHintsPreferMatchingEditorAndDifferentiateAnOpeningFromAFilter() throws {
        let host = try TaskHarness()
        let filter = TaskHarness.row("Search", 75, role: "button")
        let bar = TaskHarness.row("Destination", 748, role: "group", ref: "e2", value: "Search or enter")
        let page = TaskPage(host.frame(1, [filter, bar]), result: [:])
        var step = try XCTUnwrap(Self.route(["open"]).compile().first)
        XCTAssertEqual(page.preferredEntry(for: step)?.point, bar.center)
        step.inputGoal = TaskInputGoal(index: 1, text: "oak", purpose: .open, target: nil)
        XCTAssertEqual(page.preferredEntry(for: step)?.point, bar.center)
        XCTAssertNil(TaskPage(host.frame(2, [filter]), result: [:]).preferredEntry(for: step))
        let row = TaskHarness.row("Search", 65, role: "search_field", value: "oak")
        let other = TaskHarness.row("Search", 205, role: "search_field", ref: "e3", value: "oak")
        let rewrite = try XCTUnwrap(Self.route(["search", "refine"]).compile().last)
        let list = TaskPage(host.frame(3, [row, filter]), result: [:])
        XCTAssertEqual(list.preferredEntry(for: rewrite)?.point, row.center)
        XCTAssertNil(TaskPage(host.frame(4, [row, other]), result: [:]).preferredEntry(for: rewrite))
    }

    func testADeadEndDoesNotHideAnEntryAtTheSameLocationAfterNavigating() throws {
        let host = try TaskHarness()
        let start = TaskPage(host.frame(1, [TaskHarness.row("First", 180)]), result: [:])
        let end = TaskPage(host.frame(2, [TaskHarness.row("Second", 180)]), result: [:])
        let tap = TaskTarget(point: CGPoint(x: 188, y: 72), source: "ocr", label: "Search")
        var history = SearchEntryHistory()
        history.record(tap, from: start, to: end)
        let alt = TaskTarget(point: CGPoint(x: 188, y: 224), source: "ocr", label: "Search")
        XCTAssertEqual(history.ranked([tap], on: start.frame).first?.point, tap.point)
        XCTAssertEqual(history.ranked([tap, alt], on: start.frame).map(\.point), [alt.point])
        XCTAssertEqual(history.ranked([tap, alt], on: end.frame).map(\.point), [tap.point, alt.point])
    }

    func testPlannerChoosesAnUnboundDestinationButSearchAndKnownBarsStillRunLocally() throws {
        let host = try TaskHarness()
        let icon = TaskHarness.row("Search", 72, role: "unknown")
        let bar = TaskHarness.row("Destination", 730, role: "group", ref: "e2", value: "Search or enter")
        let list = TaskPage(host.frame(1, [icon]), result: [:])
        let home = TaskPage(host.frame(2, [icon, bar]), result: [:])
        let intent = try Self.route(["open", "separate"])
        var history = TaskInputHistory(), steps = try intent.compile(), context = TaskReply()
        history.prepare(intent.inputGoals, steps: &steps, on: list)
        history.describe(in: &context)
        XCTAssertEqual(context["planNextDestination"] as? Int, 1)
        XCTAssertTrue(steps.isEmpty)
        steps = try intent.compile()
        history.prepare(intent.inputGoals, steps: &steps, on: home)
        XCTAssertEqual(steps.map { $0.inputGoal?.index }, [1])
        let lookup = try Self.route(["search", "refine"])
        steps = try lookup.compile()
        history.prepare(lookup.inputGoals, steps: &steps, on: list)
        history.describe(in: &context)
        XCTAssertNil(context["planNextDestination"])
        XCTAssertEqual(steps.map(\.text), ["oak", "green oak"])
        let named = TaskInputGoal(index: 1, text: "oak", purpose: .open, target: "Search")
        steps[0].inputGoal = named
        XCTAssertNil(list.preferredEntry(for: steps[0]))
        XCTAssertEqual(home.preferredEntry(for: steps[0])?.point, bar.center)
    }

    func testRefusalIsAnAttemptAndCorrectedTextIsAnAdditionalEventOnly() throws {
        let host = try TaskHarness()
        let step = try XCTUnwrap(Self.route(["search"]).compile().first)
        let frame = host.frame(1)
        var history = TaskInputHistory(), sent = TaskReviewHistory(), context = TaskReply()
        history.record(["text": "oak"], on: frame, step: step, reply: ["outcome": "not_dispatched"])
        history.describe(in: &context)
        try sent.update(&context)
        let first = try XCTUnwrap((context["inputEvents"] as? [TaskReply])?.first)
        XCTAssertEqual(first["outcome"] as? String, "not_dispatched")
        XCTAssertNil(first["to"])
        XCTAssertNil(first["text"])
        history.record(["text": "leaf"], on: frame, step: step, reply: ["result": ["transportStatus": "sent"]])
        history.describe(in: &context)
        try sent.update(&context)
        XCTAssertEqual(context["priorInputCount"] as? Int, 1)
        let events = try XCTUnwrap(context["inputEvents"] as? [TaskReply])
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?["text"] as? String, "leaf")
        XCTAssertEqual(events.first?["input"] as? Int, 1)
    }

    func testACompositionIsScopedToItsOwnGoalEvenWithEqualText() throws {
        let host = try TaskHarness()
        let page = TaskPage(host.frame(1), result: [:])
        let steps = try Self.route(["filter", "open"]).compile()
        let proof = TaskSearchEdit(source: page, field: nil, before: nil, text: "oak")
        let edit = TaskPendingComposition(step: steps[0], edit: proof, spelling: "oak")
        XCTAssertTrue(edit.continues(steps[0]))
        XCTAssertFalse(edit.continues(steps[1]))
        XCTAssertEqual(edit.context(on: page)["input"] as? Int, 1)
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Compare two objects"])
        controller.composition = edit
        controller.leaveComposition(on: page, pending: [steps[1]])
        XCTAssertNil(controller.composition)
    }
}

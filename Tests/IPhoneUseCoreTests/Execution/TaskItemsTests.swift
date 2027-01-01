import XCTest
@testable import IPhoneUseCore

final class TaskItemsTests: XCTestCase {
    func testOrdinaryScansAreNeverReassignedToAnUnrequestedEntry() throws {
        let scan: TaskReply = ["queries": ["site"], "terms": ["Altitude", "Water"], "limit": 11]
        for extra: TaskReply in [[:], ["target": "Woods"], ["live": true], ["section": true],
                                 ["minimum": 2, "terms": ["Lake"]]] {
            let plan = try TaskRoute(scan.merging(extra) { _, new in new })
            var steps = try plan.compile()
            var history = TaskEvidence(delegated: true)
            history.beginSelection(plan, steps: &steps)
            XCTAssertEqual(steps.last?.kind, .read)
            XCTAssertNil(history.items)
            XCTAssertEqual(try plan.compile().last?.kind, .read, "Keep local caller routes unchanged")
        }
    }

    func testOptionalIntentAndReviewGroupingArePrivateAdvisoryHints() throws {
        let selection: TaskReply = ["resultKind": "review", "first": false, "target": NSNull(),
                                    "itemCount": 2, "itemFields": ["Hours", "Fee"], "qualifiers": []]
        let fields: TaskReply = ["flags": [], "queries": ["Park"], "route": [], "selection": selection,
                                 "scope": NSNull(), "scan": NSNull()]
        let raw = try XCTUnwrap(String(data: jsonData(fields), encoding: .utf8))
        let plan = try TaskRoute.decode(raw, goal: "Park comparison", bounds: nil)
        XCTAssertEqual(plan.itemCount, 2)
        XCTAssertEqual(plan.itemFields, ["Hours", "Fee"])
        let action: TaskReply = ["op": "choose", "text": "Grove", "item": 1, "values": NSNull()]
        let decision: TaskReply = ["outcome": "act", "replace": "all", "steps": [action], "note": "", "sources": []]
        let json = try XCTUnwrap(String(data: jsonData(decision), encoding: .utf8))
        let review = try TaskReview.decode(json, delivered: [])
        XCTAssertEqual(review.steps.first?.destinationItem, 1)
        XCTAssertThrowsError(try TaskStep(["op": "choose", "text": "Grove", "item": 1], continuous: true))
        XCTAssertThrowsError(try TaskRoute(["itemCount": 2]))
    }

    func testQueryListIsReviewedBeforeSwipingAndEachEntryKeepsIdenticalFields() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Compare two parks"])
        control.routeReady = PreparedRoute(stop: {}, prepare: {
            var route = try TaskRoute(["queries": ["parks"], "terms": ["Altitude", "Water"], "limit": 11])
            route.itemCount = 2
            return route
        })
        try prepare(host)
        var first = try TaskStep(["op": "choose", "text": "Dunes"])
        first.destinationItem = 1
        var back = try TaskStep(["op": "navigate", "text": "Return"])
        back.destinationItem = 0
        var second = try TaskStep(["op": "choose", "text": "Forest"])
        second.destinationItem = 2
        planner.decisions = [TaskDecision(steps: [first], note: "", outcome: .act),
                             TaskDecision(steps: [back, second], note: "", outcome: .act),
                             TaskDecision(steps: [], note: "Sea level", outcome: .answer, sources: ["o3", "o5"])]
        let result = try host.continuous(control, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true, String(describing: result["error"]))
        XCTAssertEqual(host.calls, ["batch-inspect", "press", "tap", "tap", "tap"])
        XCTAssertEqual(planner.contexts.first?["observation"] as? String, "o2")
        let evidence = try XCTUnwrap(result["evidence"] as? [TaskReply])
        for entry in [1, 2] {
            let page = try XCTUnwrap(evidence.first { $0["item"] as? Int == entry })
            XCTAssertTrue((page["lines"] as? [String] ?? []).contains("Altitude 0"))
        }
        let items = try XCTUnwrap(planner.contexts.last?["items"] as? TaskReply)
        let visits = try XCTUnwrap(items["visits"] as? [TaskReply])
        XCTAssertEqual(visits.compactMap { $0["selection"] as? String }, ["Dunes", "Forest"])
        XCTAssertEqual(visits.compactMap { ($0["observations"] as? [String])?.first }, ["o3", "o5"])
        XCTAssertTrue(visits.allSatisfy { $0["unseenLabels"] == nil && $0["mentioned"] == nil })
    }

    func testCompactEntryReviewKeepsUnknownTitlesUntilTheListIsVisible() throws {
        for requested in [0, 1, 3] {
            let compact: TaskReply = ["flags": [], "route": [], "queries": ["溪流"], "scope": NSNull(),
                                      "selection": ["entries": requested], "scan": NSNull()]
            let raw = try XCTUnwrap(String(data: jsonData(compact), encoding: .utf8))
            let route = try TaskRoute.decode(raw, goal: "查找溪流并比较开放时间", bounds: nil)
            XCTAssertEqual(route.criteria.kind, .review)
            XCTAssertEqual(route.itemCount, requested > 0 ? requested : nil)
            XCTAssertTrue(route.readEntries)
            XCTAssertNil(route.target)
            XCTAssertEqual(try route.compile().map(\.kind), [.query])
            var visits = TaskItems(route, deferred: nil)
            var step = try TaskStep(["op": "navigate", "text": "River"])
            step.destinationItem = 1
            visits.transition(step, from: "o1")
            XCTAssertEqual(visits.readingAfterEntry(step)?.kind, .read)
            visits.record("o2")
            XCTAssertNil(visits.readingAfterEntry(step), "Reopening a visited item is not a new read")
            step.destinationItem = 0
            visits.transition(step, from: "o3")
            XCTAssertNil(visits.readingAfterEntry(step))
        }
        XCTAssertThrowsError(try TaskRoute(["entries": 2]))
    }

    func testListOnlyReviewStaysOnScreenEvenWithExtraneousOrderingHints() throws {
        let choice: TaskReply = ["resultKind": "review", "first": true,
                                 "qualifiers": ["Lake"], "target": NSNull()]
        let plan: TaskReply = ["flags": [], "queries": ["Lake"], "route": [], "selection": choice,
                               "scope": NSNull(), "scan": NSNull()]
        let raw = try XCTUnwrap(String(data: jsonData(plan), encoding: .utf8))
        let route = try TaskRoute.decode(raw, goal: "List the visible Lake names", bounds: nil)
        XCTAssertFalse(route.first)
        XCTAssertTrue(route.qualifiers.isEmpty)
        XCTAssertFalse(route.readEntries)
        XCTAssertEqual(try route.compile().map(\.kind), [.query])
        var history = TaskEvidence(delegated: true)
        var steps = try route.compile()
        history.beginSelection(route, steps: &steps)
        XCTAssertNil(history.items)
    }

    func testReviewHistoryKeepsItemIdentityAndOnlyAppendsNewEvidence() throws {
        var history = TaskReviewHistory()
        var items = try TaskItems(TaskRoute([:]), deferred: nil)
        items.record("o1")
        let first = try TaskStep(["op": "choose", "text": "Stream"])
        items.transition(first, from: "o1")
        items.record("o2")
        var review: TaskReply = ["items": items.context]
        try history.update(&review)
        items.record("o3")
        var second: TaskReply = ["items": items.context]
        try history.update(&second)
        let result = try XCTUnwrap(second["items"] as? TaskReply)
        XCTAssertEqual(result["active"] as? Int, 1)
        XCTAssertEqual(result["listViews"] as? [String], [])
        let additions = try XCTUnwrap(result["visits"] as? [TaskReply])
        XCTAssertEqual(additions.first?["observations"] as? [String], ["o3"])
        XCTAssertEqual(additions.first?["item"] as? Int, 1)
        var third: TaskReply = ["items": items.context]
        try history.update(&third)
        let thirdItems = try XCTUnwrap(third["items"] as? TaskReply)
        XCTAssertEqual((thirdItems["visits"] as? [TaskReply])?.count, 0)
        let full = try XCTUnwrap(items.context["visits"] as? [TaskReply])
        XCTAssertEqual(full.first?["observations"] as? [String], ["o2", "o3"])
    }

    func testStandaloneEntryCollectsNearbyEvidenceInSameSegmentWithNoExtraReadDecision() throws {
        for explicit in [false, true] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let control = try TaskController(entry: .delegated, fields: ["goal": "Compare the opening times"])
            control.standalone = true
            control.routeReady = PreparedRoute(stop: {}, prepare: {
                var route = try TaskRoute([:])
                route.readEntries = true
                return route
            })
            let list = host.frame(1, [TaskHarness.row("Hills", 210)])
            let entry = host.frame(2, [TaskHarness.row("Map", 168)])
            let middle = host.frame(3, body: 25)
            let end = host.frame(4, body: 140)
            let facts: TaskReply = ["contactReleaseQueued": true]
            host.replies = try [host.reply(list), host.reply(entry, source: "o1", facts: facts),
                                host.reply(middle, source: "o2", facts: facts),
                                host.reply(end, source: "o3", facts: facts)]
            var step = try TaskStep(["op": "choose", "text": "Hills"])
            step.destinationItem = 1
            var steps = [step]
            if explicit { steps.append(try TaskStep(["op": "read", "limit": 1])) }
            planner.decisions = [TaskDecision(steps: steps, note: "", outcome: .act),
                                 TaskDecision(steps: [], note: "Morning", outcome: .answer)]
            let response = try host.continuous(control, planner: planner)
            XCTAssertEqual(response["ok"] as? Bool, true, String(describing: response["error"]))
            let paths = ["batch-inspect", "tap", "swipe"] + (explicit ? [] : ["swipe"])
            XCTAssertEqual(host.calls, paths)
            XCTAssertEqual(planner.contexts.count, 2)
            XCTAssertEqual(control.reading.count, 1)
            XCTAssertEqual(control.reading.first?["observations"] as? [String],
                           explicit ? ["o2", "o3"] : ["o2", "o3", "o4"])
            let completed = try XCTUnwrap(response["completed"] as? [TaskReply])
            XCTAssertEqual(completed.first?["continuation"] as? String, explicit ? nil : "entry_read")
        }
    }

    private func prepare(_ host: TaskHarness) throws {
        var field = TaskHarness.row("Search", 58, role: "search_field", value: "parks", focused: true)
        field.identity = "editor"
        let start = host.frame(1, [field])
        let rows = [TaskHarness.row("Dunes", 223), TaskHarness.row("Forest", 405, ref: "e2")]
        let list = host.frame(2, rows)
        let detail = [TaskHarness.row("Return", 78, role: "button"), TaskHarness.row("Altitude 0", 255, ref: "e2")]
        let first = host.frame(3, detail)
        let second = host.frame(5, detail + [TaskHarness.row("Water nearby", 385, ref: "e3")])
        host.replies = try [host.reply(start), host.reply(list, source: "o1", facts: ["keyboardReleaseQueued": true]),
                            host.reply(first, source: "o2"), host.reply(host.frame(4, rows), source: "o3"),
                            host.reply(second, source: "o4")]
    }
}

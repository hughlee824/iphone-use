import XCTest
@testable import IPhoneUseCore

final class TaskReplanTests: XCTestCase {
    private let key: TaskReply = ["keyboardReleaseQueued": true]
    private let tap: TaskReply = ["contactReleaseQueued": true]
    private let answer = TaskDecision(steps: [], note: "Reached both", outcome: .answer)
    private let entry = #"{"op":"type","text":"oak","values":{"mode":"insert"},"input":2}"#
    private let submit = #"{"op":"press","text":null,"values":{"key":"return"}}"#

    private func decision(_ steps: String, outcome: String = "act", replace: String = "all",
                          note: String = "") throws -> TaskDecision {
        try TaskReview.decode("""
            {"outcome":"\(outcome)","replace":"\(replace)","sources":[],"note":"\(note)","steps":[\(steps)]}
            """, delivered: [])
    }

    private func setup(_ intent: String) throws -> TaskController {
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Compare oak and another oak"])
        controller.routeReady = PreparedRoute(stop: {}, prepare: {
            try TaskRoute.decode(intent, goal: "Compare oak and another oak", bounds: nil)
        })
        return controller
    }

    private func field(_ label: String, value: String = "") -> TaskElement {
        TaskHarness.row(label, 70, role: "search_field", value: value, focused: true)
    }

    func testNamedDestinationWinsOverAnotherFocusedSearchField() throws {
        for active in [true, false] {
            let control = try setup("""
                {"inspectFirst":false,"queries":[{"text":"oak","purpose":"filter","target":"Directory"}]}
                """)
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let directory = TaskHarness.row("Directory", 280, role: "text_field", ref: "e2", value: "", focused: true)
            let filter = TaskHarness.row("Filter", 70, role: "search_field", value: "keep")
            var original = directory
            original.focused = false
            var opened = host.frame(2, [filter, directory])
            opened.keyboard = true
            var start = host.frame(1, active ? opened.elements : [field("Filter", value: "keep"), original])
            start.keyboard = true
            host.replies = [try host.reply(start)]
            if !active { host.replies.append(try host.reply(opened, source: "o1", facts: tap)) }
            host.replies.append(try host.reply(host.frame(3), source: active ? "o1" : "o2", facts: key))
            planner.decisions = [answer]
            let result = try host.continuous(control, planner: planner)
            XCTAssertEqual(result["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, active ? ["batch-inspect", "type"] : ["batch-inspect", "tap", "type"])
            if !active { XCTAssertEqual(host.fields.dropFirst().first?["y"] as? CGFloat, directory.center.y) }
            XCTAssertEqual(host.fields.last?["text"] as? String, "oak")
            XCTAssertEqual(host.fields.last?["mode"] as? String, "insert")
        }
    }

    func testAmbiguousSearchBesideFocusedDraftLetsTheThreadChooseAnExplicitSequence() throws {
        let control = try setup("""
            {"inspectFirst":false,"queries":[{"text":"oak","purpose":"filter","target":null}]}
            """)
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let draft = TaskHarness.row("Draft", 430, role: "text_view", value: "keep", focused: true)
        let first = TaskHarness.row("Search", 80, role: "search_field", ref: "e2")
        let second = TaskHarness.row("Search", 220, role: "search_field", ref: "e3")
        var page = host.frame(1, [draft, first, second])
        page.keyboard = true
        host.replies = try [
            host.reply(page), host.reply(host.frame(2), source: "o1", facts: tap),
            host.reply(host.frame(3), source: "o2", facts: key)
        ]
        planner.decisions = [try decision("""
            {"op":"point","values":{"x":190,"y":242}},
            {"op":"type","text":"oak","values":{"mode":"insert"},"input":1}
            """), answer]
        let result = try host.continuous(control, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(planner.contexts.first?["planNextDestination"] as? Int, 1)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "type"])
        XCTAssertEqual(host.fields.dropFirst().first?["y"] as? CGFloat, second.center.y)
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
    }

    func testUnsentDestinationTapUsesTheMovedFieldInsteadOfTheOldPointOrDraft() throws {
        try verifyMovedDestination(initiallyFocused: false)
    }

    func testUnsentDestinationEditUsesTheMovedFieldInsteadOfTheDraft() throws {
        try verifyMovedDestination(initiallyFocused: true)
    }

    private func verifyMovedDestination(initiallyFocused: Bool) throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try setup("""
            {"inspectFirst":false,"queries":[{"text":"oak","purpose":"filter","target":"Directory"}]}
            """)
        func opening(_ index: Int, at top: CGFloat, draftAt other: CGFloat, focused: Bool = false) -> TaskFrame {
            let field = TaskHarness.row("Directory", top, role: "text_field", value: "", focused: focused)
            let draft = TaskHarness.row("Draft", other, role: "text_view", ref: "e2", value: "keep", focused: !focused)
            var frame = host.frame(index, [draft, field])
            frame.keyboard = true
            return frame
        }
        let facts: TaskReply = ["sourceObservationID": "o1", "rejectedObservationID": "o2",
                                "sessionClosing": false, "controlAvailable": true]
        let unsent: TaskReply = ["ok": false, "outcome": "not_dispatched", "result": facts,
                                 "error": ["code": "target_region_changed"]]
        host.replies = try [
            host.reply(opening(1, at: 80, draftAt: 340, focused: initiallyFocused)), unsent,
            host.reply(opening(2, at: 340, draftAt: 80)),
            host.reply(host.frame(3, [field("Directory")]), source: "o2", facts: tap),
            host.reply(host.frame(4), source: "o3", facts: key)
        ]
        planner.decisions = [answer]
        let result = try host.continuous(control, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        let first = initiallyFocused ? "type" : "tap"
        XCTAssertEqual(host.calls, ["batch-inspect", first, "batch-inspect", "tap", "type"])
        XCTAssertEqual(host.fields.compactMap { $0["y"] as? CGFloat }, initiallyFocused ? [362] : [102, 362])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o3")
    }

    func testNewDestinationHasNoAutomaticEditOrReadOnTheIntermediatePage() throws {
        let control = try setup("""
            {"inspectFirst":false,"queries":[{"text":"oak","purpose":"filter","target":null},
            {"text":"oak","purpose":"separate","target":"Directory"}],"reading":"document","terms":["oak"]}
            """)
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let menu = [TaskHarness.row("Search", 60, role: "button"),
                    TaskHarness.row("New", 745, role: "button", ref: "e2")]
        host.replies = try [
            host.reply(host.frame(1, [field("Collection")])),
            host.reply(host.frame(2, menu), source: "o1", facts: key),
            host.reply(host.frame(3, [field("Directory")]), source: "o2", facts: tap),
            host.reply(host.frame(4, [field("Directory", value: "oak")]), source: "o3", facts: key),
            host.reply(host.frame(5, [TaskHarness.row("Tree", 80)]), source: "o4", facts: key)
        ]
        planner.decisions = [
            try decision(#"{"op":"select","text":"o2:e2"}"#, outcome: "replan", replace: "insert",
                         note: "First result retained. Open another directory."),
            try decision(entry + "," + submit), answer
        ]
        let result = try host.continuous(control, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "tap", "type", "press"])
        XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, ["oak", "oak"])
        XCTAssertEqual(planner.contexts.compactMap { $0["observation"] as? String }, ["o2", "o3", "o5"])
        let first = try XCTUnwrap(planner.contexts.first)
        XCTAssertEqual(first["planNextDestination"] as? Int, 2)
        XCTAssertNil(first["remainingQueries"])
        XCTAssertEqual((first["remaining"] as? [TaskReply])?.count, 0)
        let last = try XCTUnwrap(planner.contexts.last)
        let events = try XCTUnwrap(last["inputEvents"] as? [TaskReply])
        XCTAssertEqual(events.compactMap { $0["input"] as? Int }, [1, 2])
        XCTAssertEqual(events.compactMap { $0["label"] as? String }, ["Collection", "Directory"])
        XCTAssertEqual(events.compactMap { $0["from"] as? String }, ["o1", "o3"])
    }

    func testWrongDestinationCanBeCorrectedWithExactlyTheSameTextAndGoal() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try setup("""
            {"inspectFirst":false,"queries":[{"text":"oak","purpose":"separate","target":null},
            {"text":"oak","purpose":"open","target":null}]}
            """)
        host.replies = try [
            host.reply(host.frame(1, [field("Filter")])),
            host.reply(host.frame(2, [TaskHarness.row("No matches", 240)]), source: "o1", facts: key),
            host.reply(host.frame(3, [field("Directory")]), source: "o2", facts: tap),
            host.reply(host.frame(4, [field("Directory", value: "oak")]), source: "o3", facts: key),
            host.reply(host.frame(5, [TaskHarness.row("Details", 100)]), source: "o4", facts: key)
        ]
        planner.decisions = [
            try decision(entry), try decision(#"{"op":"point","values":{"x":140,"y":86}}"#,
                                              outcome: "replan", note: "Used the filter. Need the destination."),
            try decision(entry + "," + submit), answer
        ]
        let result = try host.continuous(control, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "tap", "type", "press"])
        let recovered = try XCTUnwrap(planner.contexts.first { $0["observation"] as? String == "o3" })
        XCTAssertEqual(recovered["plannerProgress"] as? String, "Used the filter. Need the destination.")
        XCTAssertEqual(recovered["inputUnresolved"] as? Bool, false)
        let events = try XCTUnwrap(planner.contexts.last?["inputEvents"] as? [TaskReply])
        XCTAssertEqual(events.compactMap { $0["input"] as? Int }, [2, 2])
        XCTAssertEqual(events.compactMap { $0["label"] as? String }, ["Filter", "Directory"])
        XCTAssertEqual(events.compactMap { $0["to"] as? String }, ["o2", "o4"])
        XCTAssertEqual(events.compactMap { $0["transport"] as? String }, ["sent", "sent"])
        XCTAssertEqual(events.compactMap { $0["releaseQueued"] as? Bool }, [true, true])
        XCTAssertEqual(host.fields.compactMap { $0["reference"] as? String }, ["o1", "o1", "o2", "o3", "o4"])
    }

    func testReplanExplicitlySupersedesBothPendingAndDeferredWork() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try setup(#"{"inspectFirst":false,"queries":["old"],"terms":["read"]}"#)
        control.afterSelection = [try TaskStep(["op": "read", "terms": ["old"]], continuous: true)]
        host.replies = try [host.reply(host.frame(1, [TaskHarness.row("Next", 80)])),
                            host.reply(host.frame(2, [TaskHarness.row("Search", 80)]), source: "o1", facts: tap)]
        planner.decisions = [try decision(#"{"op":"select","text":"o1:e1"}"#, outcome: "replan",
                                          replace: "insert"), answer]
        let response = try host.continuous(control, planner: planner)
        XCTAssertEqual(response["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        XCTAssertEqual((planner.contexts.last?["remaining"] as? [TaskReply])?.count, 0)
        XCTAssertTrue(control.afterSelection.isEmpty)
    }

    func testOpeningCollectionReturnsToThreadWhichCanChooseAnyLiveControl() throws {
        for ref in ["e1", "e2"] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let control = try setup("""
                {"inspectFirst":false,"queries":[{"text":"oak","purpose":"open","target":"Search"}]}
                """)
            let entries = [TaskHarness.row("Search", 68, role: "unknown"),
                           TaskHarness.row("New", 710, role: "button", ref: "e2")]
            host.replies = try [host.reply(host.frame(1, entries)),
                                host.reply(host.frame(2, [field("Edit")]), source: "o1", facts: tap),
                                host.reply(host.frame(3), source: "o2", facts: key),
                                host.reply(host.frame(4), source: "o3", facts: key)]
            let pick = #"{"op":"select","text":"o1:\#(ref)"}"#
            let edit = #"{"op":"type","text":"oak","values":{"mode":"insert"},"input":1}"#
            planner.decisions = [try decision([pick, edit, submit].joined(separator: ",")), answer]
            let reply = try host.continuous(control, planner: planner)
            XCTAssertEqual(reply["ok"] as? Bool, true)
            XCTAssertEqual(planner.contexts.first?["observation"] as? String, "o1")
            XCTAssertEqual(planner.contexts.first?["planNextDestination"] as? Int, 1)
            XCTAssertNil(planner.contexts.first?["obstacleCode"])
            XCTAssertEqual(host.calls, ["batch-inspect", "tap", "type", "press"])
            XCTAssertEqual(host.fields.dropFirst().first?["reference"] as? String, "o1:\(ref)")
        }
    }

    func testEmptyReplanReturnsToSameThreadWithoutADeviceRoundTrip() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Inspect"])
        host.replies = [try host.reply(host.frame(1))]
        planner.decisions = [try decision("", outcome: "replan", note: "Ready to summarize"), answer]
        let response = try host.continuous(control, planner: planner)
        XCTAssertEqual(response["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect"])
        XCTAssertEqual(planner.contexts.count, 2)
        XCTAssertEqual(planner.contexts.last?["plannerProgress"] as? String, "Ready to summarize")
    }

    func testReplanRefreshReplacesAHeldProposalAndUsesTheNewView() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let control = try setup(#"{"inspectFirst":true,"queries":["old"]}"#)
        host.replies = try [host.reply(host.frame(1)), host.reply(host.frame(2))]
        planner.decisions = [try decision(#"{"op":"refresh"}"#, outcome: "replan", replace: "insert"), answer]
        let result = try host.continuous(control, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "observe"])
        XCTAssertNotNil(planner.contexts.first?["proposedSteps"])
        XCTAssertNil(planner.contexts.last?["proposedSteps"])
        XCTAssertEqual(planner.contexts.last?["observation"] as? String, "o2")
    }

    func testReplanDoesNotRetryAnUnresolvedAttemptOrChangeAnExplicitBlock() throws {
        for unresolved in [false, true] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let control = try TaskController(entry: .delegated, fields: ["goal": "Look up oak"])
            host.replies = try [host.reply(host.frame(1)), host.reply(host.frame(2), source: "o1",
                                                                    facts: unresolved ? [:] : key)]
            planner.decisions = [try decision(entry, outcome: "replan"),
                                 TaskDecision(steps: [], note: "Operator needed", outcome: .blocked)]
            let reply = try host.continuous(control, planner: planner)
            XCTAssertEqual(reply["ok"] as? Bool, false)
            XCTAssertEqual(host.calls, ["batch-inspect", "type"])
            XCTAssertEqual(reply["inputUnresolved"] as? Bool, unresolved)
        }
    }
}

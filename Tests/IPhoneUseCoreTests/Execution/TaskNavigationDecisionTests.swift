import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskNavigationDecisionTests: XCTestCase {
    private let answer = TaskDecision(steps: [], note: "Blue", outcome: .answer, sources: ["o2"])

    private func route(_ title: String, inspect: Bool = false) throws -> TaskController {
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read the color chooser"])
        control.routeReady = PreparedRoute(stop: {}, prepare: {
            var route = try TaskRoute(["route": [title]])
            route.inspectFirst = inspect
            return route
        })
        return control
    }

    func testNoWordOrRoleRequiresASecondDecision() throws {
        for role in ["switch", "button", "unknown"] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let row = TaskHarness.row("Edit palette", 148, role: role, value: "0")
            let control = try route(row.label)
            host.replies = try [
                host.reply(host.frame(1, [row])),
                host.reply(host.frame(2, [row]), source: "o1", facts: ["contactReleaseQueued": true])
            ]
            planner.decisions = [answer]
            let report = try host.continuous(control, planner: planner)
            XCTAssertEqual(report["ok"] as? Bool, true)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
            XCTAssertEqual(planner.images, [Data([2])])
            XCTAssertNil(planner.contexts.first?["obstacleCode"])
        }
    }

    func testAddressedStepsRunIdenticallyOnAgentResumeAndDelegatedReview() throws {
        let steps: [TaskReply] = [
            ["op": "point", "x": 74, "y": 251, "text": "Send"],
            ["op": "refresh"],
            ["op": "point", "x": 74, "y": 251, "text": "Delete"],
            ["op": "select", "text": "o1:e1"]
        ]
        for delegated in [false, true] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let control = try commandController(steps, planner: planner, delegated: delegated)
            func screen(_ index: Int) -> TaskFrame {
                let ref = index == 1 ? "e1" : "e8"
                var row = TaskHarness.row("Changed", 200, role: "text_field", ref: ref, focused: true)
                row.identity = "same-object"
                row.disabled = true
                var frame = host.frame(index, [row])
                frame.axLease = "one-lease"
                frame.partial = true
                frame.stable = false
                frame.interrupted = true
                return frame
            }
            let release = ["contactReleaseQueued": true]
            host.replies = try [
                host.reply(screen(1)), host.reply(screen(2), source: "o1", facts: release),
                host.reply(screen(3)), host.reply(screen(4), source: "o3", facts: release),
                host.reply(screen(5), source: "o4", facts: release)
            ]
            let result = try host.continuous(control, planner: delegated ? planner : nil)
            XCTAssertEqual(result["ok"] as? Bool, true, "\(result["stopReason"] ?? "-")")
            XCTAssertEqual(host.calls, ["batch-inspect", "tap", "observe", "tap", "tap"])
            let taps = host.fields.filter { $0["x"] != nil }
            XCTAssertEqual(taps.compactMap { $0["reference"] as? String }, ["o1", "o3", "o4"])
            XCTAssertEqual(taps.compactMap { $0["x"] as? CGFloat }, [74, 74, 190])
            XCTAssertEqual(taps.compactMap { $0["y"] as? CGFloat }, [251, 251, 222])
            XCTAssertEqual((result["completed"] as? [TaskReply])?.count, 4)
            XCTAssertEqual(planner.contexts.count, delegated ? 2 : 0)
        }
    }

    func testExactSelectionReachesHostEvenIfCompactProjectionHasNoRows() throws {
        let selection: TaskReply = ["op": "select", "text": "o1:e28"]
        for delegated in [false, true] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let control = try commandController([selection], planner: planner, delegated: delegated)
            if delegated { planner.decisions[1] = answer }
            var source = host.frame(1)
            source.partial = true
            host.replies = try [
                host.reply(source),
                host.reply(host.frame(2), source: "o1", facts: ["contactReleaseQueued": true])
            ]
            let reply = try host.continuous(control, planner: delegated ? planner : nil)
            XCTAssertEqual(reply["ok"] as? Bool, true, "\(reply["stopReason"] ?? "-")")
            XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
            XCTAssertEqual(host.fields.last?["reference"] as? String, "o1:e28")
            XCTAssertNil(host.fields.last?["x"])
            XCTAssertNil(host.fields.last?["y"])
        }
    }

    private func commandController(_ steps: [TaskReply], planner: TaskPlannerStub,
                                   delegated: Bool) throws -> TaskController {
        if delegated {
            let fields: TaskReply = ["outcome": "act", "note": "Proceed", "sources": ["o1"],
                                     "replace": "first", "steps": steps]
            let raw = try XCTUnwrap(String(data: jsonData(fields), encoding: .utf8))
            planner.decisions = [try TaskReview.parse(raw, delivered: ["o1"]),
                                 TaskDecision(steps: [], note: "Done", outcome: .answer, sources: ["o5"])]
            return try route("Palette", inspect: true)
        }
        let input: TaskReply = ["ticket": UUID().uuidString, "steps": steps]
        return try TaskController(entry: .resume, fields: input) { _ in
            ["goal": "Inspect controls", "revisions": 0, "operations": 1,
             "display": "one", "bundle": "test.reader", "completed": [], "remaining": [],
             "truncated": false, "pages": []]
        }
    }

    func testPlannerMayDeclineAProposalWithoutInput() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let item = TaskHarness.row("Edit palette", 154, role: "switch")
        host.replies = [try host.reply(host.frame(1, [item]))]
        planner.decisions = [TaskDecision(steps: [], note: "Stop", outcome: .blocked)]
        let result = try host.continuous(route(item.label, inspect: true), planner: planner)
        XCTAssertEqual(result["plannerOutcome"] as? String, "blocked")
        XCTAssertEqual(host.calls, ["batch-inspect"])
    }

    func testAnApplicationWithNoProjectedControlsCanBeReadWithoutAnotherTap() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        var destination = host.frame(2)
        destination.partial = true
        host.replies = try [
            host.reply(host.frame(1, [TaskHarness.row("Palette", 157)])),
            host.reply(destination, source: "o1", facts: ["contactReleaseQueued": true])
        ]
        planner.decisions = [answer]
        let reply = try host.continuous(route("Palette"), planner: planner)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(reply["inputUnresolved"] as? Bool, false)
        XCTAssertEqual(planner.images, [Data([2])])
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
    }

    func testOnlyTheCurrentApplicationsSheetIsADelegatedDestination() throws {
        func node(_ role: String, pid: Int, external: Bool = false) -> AXNode {
            AXNode(index: role == "application" ? 0 : 1, parent: nil, role: role, attributes: [
                "externalProcessReference": external, "nativeElement": ["pid": pid]
            ])
        }
        let root = node("application", pid: 28)
        let sheet = node("sheet", pid: 28)
        XCTAssertTrue(TaskFrame.ownedSheet([sheet], root: root))
        for foreign in [node("sheet", pid: 9), node("sheet", pid: 28, external: true),
                        node("alert", pid: 28), node("action_sheet", pid: 28)] {
            XCTAssertFalse(TaskFrame.ownedSheet([sheet, foreign], root: root))
        }
        XCTAssertFalse(TaskFrame.ownedSheet([sheet], root: nil))
        let host = try TaskHarness(), planner = TaskPlannerStub()
        var destination = host.frame(2, [TaskHarness.row("Blue", 275)])
        destination.interrupted = true
        destination.applicationSheet = true
        XCTAssertTrue(TaskPage(destination, result: [:]).frame.interrupted)
        host.replies = try [
            host.reply(host.frame(1, [TaskHarness.row("Palette", 157)])),
            host.reply(destination, source: "o1", facts: ["contactReleaseQueued": true])
        ]
        planner.decisions = [answer]
        let reply = try host.continuous(route("Palette"), planner: planner)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        XCTAssertEqual(planner.contexts.last?["presentation"] as? String, "applicationSheet")
    }

    func testAnUnfamiliarRefusalWithNoDispatchCanTakeAnAlternativePath() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let first = TaskHarness.row("Catalog", 182)
        let live = TaskHarness.row("Index", 311, ref: "e3")
        let code = "new_preflight_condition"
        let facts: TaskReply = ["sourceObservationID": "o1", "controlAvailable": true, "sessionClosing": false]
        let refusal: TaskReply = ["ok": false, "result": facts, "outcome": "not_dispatched", "error": ["code": code]]
        host.replies = try [
            host.reply(host.frame(1, [first])), refusal, host.reply(host.frame(2, [live])),
            host.reply(host.frame(3, [TaskHarness.row("Blue", 201)]), source: "o2",
                       facts: ["contactReleaseQueued": true])
        ]
        let alternate = try TaskStep(["op": "navigate", "text": "Index"])
        planner.decisions = [
            TaskDecision(steps: [alternate], note: "Use the index", outcome: .act),
            TaskDecision(steps: [], note: "Blue", outcome: .answer, sources: ["o3"])
        ]
        let result = try host.continuous(route("Catalog"), planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "observe", "tap"])
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
        XCTAssertEqual(host.fields.last?["y"] as? CGFloat, live.center.y)
        XCTAssertEqual(planner.contexts.first?["obstacleCode"] as? String, code)
        XCTAssertEqual(planner.images, [Data([2]), Data([3])])
        XCTAssertEqual(result["lastObstacle"] as? String, code)
    }

    func testEvidenceReadsARowLeftToRightAcrossBaselineJitter() throws {
        let host = try TaskHarness()
        let labels = [("Right", 211, 191), ("Next", 54, 218), ("Left", 56, 196)]
        let lines = labels.map { name, left, top in
            TaskLine(text: name, box: CGRect(x: left, y: top, width: 85, height: 18))
        }
        let page = TaskPage(host.frame(1, lines: lines), result: [:])
        var history = TaskEvidence(delegated: true)
        history.collect(page, vision: host.images[Data([1])], terms: [])
        XCTAssertEqual(history.pages.first?["lines"] as? [String], ["Left", "Right", "Next"])
    }
}

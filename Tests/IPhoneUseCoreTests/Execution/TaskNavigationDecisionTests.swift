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

    func testTheThreadCanDistinguishOpeningAViewFromChangingItsContents() throws {
        for kind in ["navigate", "select", "point", "proceed"] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let title = "Edit palette"
            let menu = TaskHarness.row(title, 206, role: "unknown", value: "0")
            let chooser = TaskHarness.row("Blue", 275, role: "button")
            host.replies = try [host.reply(host.frame(1, [menu])),
                                host.reply(host.frame(2, [chooser]), source: "o1",
                                           facts: ["contactReleaseQueued": true])]
            let control = try route(title, inspect: kind == "proceed")
            let decision: TaskDecision
            if kind == "proceed" {
                decision = TaskDecision(steps: [], note: "", outcome: .proceed, sources: ["o1"])
            } else {
                var operation: TaskReply = ["op": kind, "text": kind == "select" ? "o1:e1" : title]
                if kind == "point" {
                    operation["x"] = menu.center.x
                    operation["y"] = menu.center.y
                }
                let fields: TaskReply = ["outcome": "act", "note": "Opens a chooser", "sources": ["o1"],
                                         "replace": "first", "steps": [operation]]
                let raw = try XCTUnwrap(String(data: jsonData(fields), encoding: .utf8))
                decision = try TaskReview.parse(raw, delivered: ["o1"])
            }
            planner.decisions = [decision, answer]
            let report = try host.continuous(control, planner: planner)
            XCTAssertEqual(report["ok"] as? Bool, true, kind)
            XCTAssertEqual(host.calls, ["batch-inspect", "tap"], kind)
            XCTAssertEqual(planner.images, [Data([1]), Data([2])], kind)
            XCTAssertEqual(host.fields.last?["reference"] as? String, "o1")
            let review = try XCTUnwrap(planner.contexts.first)
            XCTAssertEqual(review["readOnly"] as? Bool, false)
            XCTAssertNotNil(review["ax"])
            if kind != "proceed" {
                XCTAssertEqual(review["obstacleCode"] as? String, "task_navigation_review")
                XCTAssertEqual((review["remaining"] as? [TaskReply])?.count, 1)
            }
        }
    }

    func testNavigationDecisionOnlyAppliesToTheImmediateStep() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let row = TaskHarness.row("Edit palette", 148, role: "button")
        let first = try TaskStep(["op": "navigate", "text": row.label])
        let control = try route(row.label)
        host.replies = try [host.reply(host.frame(1, [row])),
                            host.reply(host.frame(2, [row]), source: "o1", facts: ["contactReleaseQueued": true])]
        planner.decisions = [TaskDecision(steps: [first, first], note: "", outcome: .act), answer]
        let report = try host.continuous(control, planner: planner)
        XCTAssertEqual(report["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap"])
        XCTAssertEqual(planner.contexts.compactMap { $0["obstacleCode"] as? String },
                       ["task_navigation_review", "task_navigation_review"])
    }

    func testAReadOnlyDecisionCannotOperateAValue() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let item = TaskHarness.row("Edit palette", 154, role: "switch")
        let blocked = TaskDecision(steps: [], note: "Only a switch", outcome: .blocked)
        let selection = try TaskStep(["op": "select", "text": "o1:e1"], continuous: true, selection: true)
        host.replies = [try host.reply(host.frame(1, [item]))]
        planner.decisions = [TaskDecision(steps: [selection], note: "", outcome: .act), blocked]
        let result = try host.continuous(route(item.label), planner: planner)
        XCTAssertEqual(result["plannerOutcome"] as? String, "blocked")
        XCTAssertEqual(planner.contexts.last?["sameView"] as? Bool, true)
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

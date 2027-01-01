import XCTest
@testable import IPhoneUseCore

final class TaskControlTests: XCTestCase {
    func testJoinedUnicodeSurvivesGoalQueryCorrectionAndPlannerDecoding() throws {
        let previous = "می\u{200C}روم"
        let text = "e\u{301} 👨‍👨‍👧‍👦 👩🏽‍💻"
        let raw: TaskReply = ["op": "query", "text": text, "before": previous, "submit": false]
        let goal = "\(previous)\n\(text)"
        let controller = try TaskController(entry: .delegated, fields: ["goal": goal, "bounds": previous])
        XCTAssertTrue(controller.plan.goal.utf8.elementsEqual(goal.utf8))
        let data = try jsonData(["steps": [raw], "note": text])
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        let decision = try CodexDecision.parse(json, selection: true)
        let route = try TaskRoute(["queries": [text], "before": previous, "live": true])
        let input = try TaskPlan(jsonData(["goal": text, "steps": [raw]]))
        for steps in [decision.steps, try route.compile(), input.steps] {
            let step = try XCTUnwrap(steps.first)
            XCTAssertTrue(step.text.utf8.elementsEqual(text.utf8))
            XCTAssertTrue(try XCTUnwrap(step.before).utf8.elementsEqual(previous.utf8))
            XCTAssertFalse(step.submit)
        }
    }

    func testCommandControlsStayDistinctFromUnicodeFormatting() {
        for control in ["\0", "\u{1B}", "\u{7F}", "\u{85}", "\u{9F}"] {
            let raw = "one\(control)two"
            XCTAssertNil(TaskPlan.descriptionText(raw))
            XCTAssertNil(TaskPlan.text(raw))
        }
        XCTAssertNotNil(TaskPlan.descriptionText("first\r\nsecond\tthird"))
        XCTAssertNil(TaskPlan.text("x\ny"))
    }

    func testPlannerAndAgentPreserveTheSameLongVerbatimQuery() throws {
        let text = String(repeating: "  café2中文", count: 80)
        let raw: TaskReply = ["op": "query", "text": text, "before": text]
        let instruction = String(repeating: "a", count: 9000)
        let json = try XCTUnwrap(String(data: jsonData(["steps": [raw], "note": instruction]), encoding: .utf8))
        let decision = try CodexDecision.parse(json, selection: true)
        let route = try TaskRoute(["queries": [text], "before": text])
        let input = try TaskPlan(jsonData(["goal": "Read", "steps": [raw]]))
        for steps in [decision.steps, try route.compile(), input.steps] {
            let command = try XCTUnwrap(steps.first)
            XCTAssertTrue(command.text.utf8.elementsEqual(text.utf8))
            XCTAssertTrue(try XCTUnwrap(command.before).utf8.elementsEqual(text.utf8))
        }
    }

    func testCompatibilityPlanRunsPointRefreshAndLiveSelectionInOrder() throws {
        let host = try TaskHarness()
        let release = ["contactReleaseQueued": true]
        func current(_ index: Int) -> TaskFrame {
            var row = TaskHarness.row("Title", 112)
            row.identity = "row"
            var frame = host.frame(index, [row])
            frame.axLease = "same"
            return frame
        }
        host.replies = try [
            host.reply(current(1)),
            host.reply(host.frame(2), source: "o1", facts: release),
            host.reply(current(3)),
            host.reply(host.frame(4), source: "o3", facts: release)
        ]
        let result = try host.run([["op": "point", "x": 27, "y": 110], ["op": "refresh"],
                                   ["op": "select", "text": "o1:e1"]])
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "observe", "tap"])
        XCTAssertEqual(host.fields[1]["x"] as? CGFloat, 27)
        XCTAssertEqual(host.fields[1]["y"] as? CGFloat, 110)
    }

    func testInvalidStepsAndUnknownOperationsFailBeforeHostAdmission() throws {
        let invalid: [TaskReply] = [
            [:], ["goal": "Read"], ["goal": "Text", "provider": "other"], ["goal": "Read", "allowCodex": 1],
            ["goal": "Read", "steps": [["op": "read", "limit": true] as TaskReply]],
            ["goal": "Read", "steps": [["op": "read", "limit": 0] as TaskReply]],
            ["goal": "Read", "steps": [["op": "read", "direction": "left"]]],
            ["goal": "Read", "steps": Array(repeating: ["op": "read"], count: 5_000)],
            ["goal": "Read", "steps": [["op": "read"], ["op": "open", "text": "unknown"]]],
            ["goal": "Read", "steps": [["op": "query", "text": "Hello\n"]]],
            ["goal": "Read", "provider": "agent", "allowCodex": true],
            ["goal": "Read", "steps": [["op": "navigate", "text": "Profile", "x": 44] as TaskReply]]
        ]
        for raw in invalid {
            XCTAssertThrowsError(try TaskPlan(jsonData(raw)), "\(raw.keys.sorted())")
        }
        XCTAssertFalse(try TaskPlan(jsonData(["goal": "Plan", "steps": [["op": "read"]]])).mayDelegate)
        XCTAssertTrue(try TaskPlan(jsonData(["goal": "Plan", "allowCodex": true])).mayDelegate)
    }

    func testPlannerAcceptsOnlyCurrentTurnTypedOutputAndNoToolRequests() throws {
        var stream = CodexDecision(thread: "new", turn: "first")
        let raw = #"{"steps":[{"op":"read","limit":2,"text":null}],"note":"Continue"}"#
        let message = ["type": "agentMessage", "text": raw]
        func event(_ item: TaskReply, thread: String, turn: String) -> TaskReply {
            ["method": "item/completed", "params": ["threadId": thread, "turnId": turn, "item": item] as TaskReply]
        }
        XCTAssertNil(try stream.receive(event(message, thread: "old", turn: "first")))
        XCTAssertNil(try stream.receive(event(message, thread: "new", turn: "other")))
        XCTAssertNil(stream.final)
        XCTAssertThrowsError(try stream.receive(["method": "item/tool/call", "id": 2]))
        XCTAssertThrowsError(try stream.receive(event(["type": "commandExecution"], thread: "new", turn: "first")))
        XCTAssertNil(try stream.receive(event(message, thread: "new", turn: "first")))
        let turn = ["id": "first", "status": "completed"]
        let params: TaskReply = ["threadId": "new", "turn": turn]
        let done = try XCTUnwrap(stream.receive(["method": "turn/completed", "params": params]))
        XCTAssertEqual(done, raw)
        XCTAssertEqual(try CodexDecision.parse(done).steps.first?.limit, 2)
        XCTAssertThrowsError(try CodexDecision.parse(#"{"steps":[{"op":"arbitrary"}],"note":""}"#))
        XCTAssertThrowsError(try CodexConnection.flags([]))
        XCTAssertTrue(try CodexConnection.flags(["shell_tool"]).contains("shell_tool"))
    }

    func testApplicationNameMustResolveExactlyOnce() throws {
        let catalog = try AppCatalog(["apps": [
            ["name": "View", "bundleIdentifier": "one.app"],
            ["name": "View", "bundleIdentifier": "two.app"],
            ["name": "Reader", "bundleIdentifier": "third.app"]
        ]])
        XCTAssertThrowsError(try catalog.taskApplication("View"))
        XCTAssertThrowsError(try catalog.taskApplication("Read"))
        XCTAssertEqual(try catalog.taskApplication("READER"), "third.app")
        XCTAssertEqual(try catalog.taskApplication("two.app"), "two.app")
    }

    func testNavigationUsesTheProvidedLabelAndAsksOnlyForDistinctMatches() throws {
        let host = try TaskHarness()
        let items = [TaskHarness.row("Buy", 220), TaskHarness.row("Mode", 290, role: "switch"),
                     TaskHarness.row("Topic", 350), TaskHarness.row("Topic", 390)]
        let page = TaskPage(host.frame(1, items), result: [:])
        for item in items.prefix(2) {
            let step = try TaskStep(["op": "navigate", "text": item.label])
            XCTAssertTrue(item.box.contains(try XCTUnwrap(page.target(step)?.point)))
        }
        XCTAssertThrowsError(try page.target(TaskStep(["op": "navigate", "text": "Topic"])))
        let choice = try TaskStep(["op": "choose", "text": "Topic", "first": true])
        XCTAssertEqual(try page.target(choice)?.point.y, 372)
    }

    func testTranslatedEdgeEvidenceIgnoresStaticChromeAndOppositeDirection() {
        let initial = (0..<300).map { UInt64(1) << (($0 * 37 + $0 * $0 / 4) % 64) }
        let moved = Array(initial.dropFirst(110)) + [UInt64](repeating: 0, count: 110)
        XCTAssertTrue(TaskMotion.moved(initial, moved, upward: false))
        XCTAssertTrue(TaskMotion.moved(moved, initial, upward: true))
        XCTAssertFalse(TaskMotion.moved(initial, initial, upward: false))
        XCTAssertFalse(TaskMotion.moved(initial, moved, upward: true))
        XCTAssertFalse(TaskMotion.moved([], [], upward: false))
    }
}

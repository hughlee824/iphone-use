import XCTest
@testable import IPhoneUseCore

final class TaskControlTests: XCTestCase {
    func testUnknownOperationsAndOverBudgetPlansFailBeforeHostAdmission() throws {
        let invalid: [TaskReply] = [
            [:], ["goal": "Read"], ["goal": "Text", "provider": "other"], ["goal": "Read", "allowCodex": 1],
            ["goal": "Read", "steps": [["op": "read", "limit": true] as TaskReply]],
            ["goal": "Read", "steps": [["op": "read", "limit": 9] as TaskReply]],
            ["goal": "Read", "steps": [["op": "read", "direction": "left"]]],
            ["goal": "Read", "steps": Array(repeating: ["op": "read"], count: 9)],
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

    func testTaskRejectsStateChangesAndDistinctMatches() throws {
        let host = try TaskHarness()
        let items = [TaskHarness.row("Buy", 220), TaskHarness.row("Mode", 290, role: "switch"),
                     TaskHarness.row("Topic", 350), TaskHarness.row("Topic", 390)]
        let page = TaskPage(host.frame(1, items), result: [:])
        for label in ["Buy", "Mode", "Topic"] {
            let step = try TaskStep(["op": "navigate", "text": label])
            XCTAssertThrowsError(try page.target(step))
        }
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

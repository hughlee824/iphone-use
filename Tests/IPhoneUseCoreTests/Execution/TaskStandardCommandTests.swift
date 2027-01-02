import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskStandardCommandTests: XCTestCase {
    private let key: TaskReply = ["keyboardReleaseQueued": true]
    private let touch: TaskReply = ["contactReleaseQueued": true]
    private let answer = TaskDecision(steps: [], note: "Reviewed", outcome: .answer)

    private func decision(_ steps: String) throws -> TaskDecision {
        try TaskReview.decode("""
            {"outcome":"act","replace":"first","sources":[],"note":"","steps":[\(steps)]}
            """, delivered: [])
    }

    func testAllStandardOperationsHaveMatchingBatchAndReviewPayloads() throws {
        let args: [StandardOperation: TaskReply] = [
            .type: ["text": "北 café\n👩🏽‍💻", "mode": "replace"], .press: ["key": "return"],
            .tap: ["x": 90, "y": 30], .doubleTap: ["x": 90, "y": 30],
            .longPress: ["x": 45, "y": 99, "duration": 0.65],
            .swipe: ["fromX": 200, "fromY": 370, "toX": 80, "toY": 370, "velocity": 350],
            .pinch: ["x": 175, "y": 310, "fromDistance": 30, "toDistance": 70]
        ]
        for operation in StandardOperation.allCases {
            let fields = try XCTUnwrap(args[operation])
            let name = operation.rawValue
            let input = fields.merging(["op": name]) { $1 }
            let batch = try BatchPlan(JSONSerialization.data(withJSONObject: [input]))
            let taskName = operation == .tap ? "point" : name
            let values = fields.filter { $0.key != "text" }
            let compact: TaskReply = ["op": taskName, "text": fields["text"] ?? NSNull(), "values": values]
            let reply = try decision(XCTUnwrap(String(data: jsonData(compact), encoding: .utf8)))
            let step = try XCTUnwrap(reply.steps.first)
            let direct = try DeviceAction(operation: name, request: fields.merging(["reference": "o1"]) { $1 },
                                          allowScreenText: true)
            XCTAssertEqual(direct.kind, name)
            if operation == .tap {
                XCTAssertEqual(step.locator?.point, CGPoint(x: 90, y: 30))
                continue
            }
            guard case let .command(command) = batch.steps.first else { return XCTFail(name) }
            let requested = try XCTUnwrap(step.command)
            XCTAssertEqual(command.operation, operation)
            XCTAssertEqual(requested.operation, operation)
            XCTAssertTrue(NSDictionary(dictionary: requested.fields).isEqual(to: fields))
            XCTAssertTrue(NSDictionary(dictionary: command.fields).isEqual(to: fields))
            let reparsed = try TaskStep(step.value)
            XCTAssertTrue(NSDictionary(dictionary: reparsed.value).isEqual(to: input))
        }
    }

    func testPointTypePressOneDecisionNoEditorNoReacquisition() throws {
        let planner = TaskPlannerStub(), host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Find trees"])
        planner.decisions = [try decision("""
            {"op":"point","text":"Edit","values":{"x":136,"y":66}},
            {"op":"type","text":"trees","values":{"mode":"replace"}},
            {"op":"press","text":null,"values":{"key":"return"}}
            """), answer]
        host.replies = try [host.reply(host.frame(1)), host.reply(host.frame(2), source: "o1", facts: touch),
                            host.reply(host.frame(3), source: "o2", facts: key),
                            host.reply(host.frame(4), source: "o3", facts: key)]
        let response = try host.continuous(control, planner: planner)
        XCTAssertEqual(response["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "type", "press"])
        XCTAssertEqual(host.fields.compactMap { $0["reference"] as? String }, ["o1", "o1", "o2", "o3"])
        XCTAssertEqual(host.fields[2]["mode"] as? String, "replace")
        XCTAssertEqual(host.fields.last?["key"] as? String, "return")
        XCTAssertEqual(planner.contexts.count, 2)
        let attempts = try XCTUnwrap(response["stepAttempts"] as? [TaskReply])
        XCTAssertEqual(attempts.compactMap { $0["operations"] as? [String] }, [["tap"], ["type"], ["press"]])
        XCTAssertEqual(attempts.compactMap { $0["plannerTurn"] as? Int }, [1, 1, 1])
    }

    func testDirectStepsUseTheBatchCommandDefaultsAndFieldsInBothModes() throws {
        let raw = ["op": "type", "text": "  👩🏾‍💻\n"]
        let command = try StandardCommand(.type, step: raw)
        for continuous in [false, true] {
            let step = try TaskStep(raw, continuous: continuous)
            let parsed = try XCTUnwrap(step.command)
            XCTAssertTrue(NSDictionary(dictionary: parsed.fields).isEqual(to: command.fields))
            XCTAssertEqual(step.text, raw["text"])
            XCTAssertEqual(step.value["mode"] as? String, "insert")
            XCTAssertNil(step.locator)
            XCTAssertNil(step.before)
            XCTAssertTrue(step.terms.isEmpty)
            XCTAssertThrowsError(try TaskStep(["op": "press", "key": "return", "limit": 1],
                                              continuous: continuous)) { error in
                XCTAssertEqual((error as? IPhoneUseError)?.code, "invalid_action")
            }
        }
    }

    func testDirectEditsPreserveWhitespaceEmptyReplacementAndRepeatedActions() throws {
        let host = try TaskHarness()
        let insert = ["op": "type", "text": " \n "]
        let steps = [insert, insert, ["op": "type", "text": "", "mode": "replace"],
                     ["op": "type", "text": "a", "mode": "append"], ["op": "press", "key": "left"]]
        host.replies = [try host.reply(host.frame(1))]
        for index in 1...steps.count {
            host.replies.append(try host.reply(host.frame(index + 1), source: "o\(index)", facts: key))
        }
        let reply = try host.run(steps)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "type", "type", "type", "press"])
        XCTAssertEqual(host.fields.compactMap { $0["text"] as? String }, [" \n ", " \n ", "", "a"])
        XCTAssertEqual(host.fields.compactMap { $0["mode"] as? String }, ["insert", "insert", "replace", "append"])
    }

    func testUncertainDirectEditCannotTriggerReturnOrReplay() throws {
        let host = try TaskHarness()
        var refusal = try host.reply(host.frame(2), source: "o1", facts: ["writeUncertain": true])
        refusal["error"] = ["code": "native_hid_disconnected"]
        host.replies = [try host.reply(host.frame(1)), refusal]
        let reply = try host.run([["op": "type", "text": "y"], ["op": "press", "key": "return"]])
        XCTAssertEqual(host.calls, ["batch-inspect", "type"])
        XCTAssertEqual(reply["inputUnresolved"] as? Bool, true)
        XCTAssertEqual(reply["automaticReplayAllowed"] as? Bool, false)
    }

    func testUnresolvedSearchHasNoKeyboardDispatchAndSameThreadCanChooseType() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Filter"])
        controller.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["queries": ["fern"]]) })
        planner.decisions = [try decision(#"{"op":"type","text":"fern","values":{"mode":"insert"}}"#), answer]
        host.replies = try [host.reply(host.frame(1)), host.reply(host.frame(2), source: "o1", facts: key)]
        let result = try host.continuous(controller, planner: planner)
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type"])
        let attempts = try XCTUnwrap(result["stepAttempts"] as? [TaskReply])
        XCTAssertEqual(attempts.first?["operations"] as? [String], [])
        XCTAssertEqual(attempts.first?["sent"] as? Int, 0)
        XCTAssertEqual(attempts.last?["sent"] as? Int, 1)
        let state = try XCTUnwrap(planner.contexts.first?["inputState"] as? TaskReply)
        XCTAssertEqual(state["typeRequested"] as? Bool, false)
        XCTAssertEqual(planner.contexts.first?["readOnly"] as? Bool, false)
        XCTAssertEqual(planner.contexts.last?["enteredQueries"] as? [String], ["fern"])
    }

    func testLiteralCorrectionDoesNotQueueTheSameQueryAgain() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Search"])
        controller.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["queries": ["elm"]]) })
        planner.decisions = [try decision("""
            {"op":"type","text":"elm","values":{"mode":"replace"}},
            {"op":"press","text":null,"values":{"key":"return"}}
            """), answer]
        host.replies = try [host.reply(host.frame(1)), host.reply(host.frame(2), source: "o1", facts: key),
                            host.reply(host.frame(3), source: "o2", facts: key)]
        let reply = try host.continuous(controller, planner: planner)
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "press"])
        XCTAssertEqual(controller.issued, ["elm"])
        XCTAssertEqual(planner.contexts.last?["remainingQueries"] as? [String], [])
        let state = try XCTUnwrap(planner.contexts.last?["inputState"] as? TaskReply)
        XCTAssertEqual(state["typeReportedSent"] as? Bool, true)
        XCTAssertEqual(state["pressReportedSent"] as? Bool, true)
        XCTAssertEqual(state["submissionReleased"] as? Bool, true)
        XCTAssertEqual(state["key"] as? String, "return")
        XCTAssertEqual(planner.contexts.count, 2)
    }
}

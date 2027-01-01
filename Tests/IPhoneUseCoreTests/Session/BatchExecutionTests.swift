import Foundation
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

final class BatchExecutionTests: XCTestCase {
    typealias Reply = [String: Any]
    private let bounds = ScreenRect(CGRect(x: 0, y: 0, width: 390, height: 844))
    private let token = UUID().uuidString
    private let form = """
    [{"op":"type","text":"Ada"},{"op":"type","mode":"replace","text":"Wang"}]
    """

    private func editor(_ ref: String, _ key: String) -> BatchElement {
        BatchElement(ref: ref, parent: nil, role: "text_field", label: key,
                     rect: bounds, identity: key)
    }

    private func inspect(_ id: String, _ elements: [BatchElement], context: String = "test",
                         stable: Bool = true) throws -> Reply {
        let frame = BatchFrame(observation: id, screen: bounds, elements: elements, context: context, stable: stable)
        return ["ok": true, "frame": try JSONSerialization.jsonObject(with: JSONEncoder().encode(frame)),
                "result": ["observation": id]]
    }

    private func sent(_ id: String, paste: Bool = false) -> Reply {
        var result: Reply = ["transportStatus": "sent", "afterObservationID": id]
        result["sourceObservationID"] = id == "o2" ? "o1" : "o2"
        if paste {
            result["pasteboard"] = ["restorePending": true, "writeUncertain": false, "transactionID": token,
                                    "ownershipConfirmed": true, "sourceObservationID": "o1"]
        }
        return ["ok": false, "outcome": "unknown", "result": result, "requiresObservation": true,
                "error": ["code": "native_input_unacknowledged"],
                "observation": ["ok": true, "result": ["observation": id]] as Reply]
    }

    private func fields(_ id: String, context: String = "test") throws -> Reply {
        let editors = [
            editor(id == "o1" ? "e1" : "e4", "first"),
            editor(id == "o1" ? "e2" : "e7", "last")
        ]
        return try inspect(id, editors, context: context)
    }

    func testKeyboardEditsUseOnlyTheCurrentObservationAndKeepUnknownReceipts() throws {
        var references = [String]()
        let run = BatchExecution(session: "test") { operation, fields in
            let ref = try XCTUnwrap(fields["reference"] as? String)
            if operation == "batch-inspect" { return try self.fields(ref) }
            XCTAssertEqual(operation, "type")
            references.append(ref)
            let action = try DeviceAction(operation: operation, request: fields, allowScreenText: true)
            XCTAssertNil(action.expectedText)
            XCTAssertEqual(action.fields["mode"] as? String, references.count == 1 ? "insert" : "replace")
            return self.sent("o\(references.count + 1)")
        }
        let reply = run.run(try BatchPlan(Data(form.utf8)), reference: "o1")
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(reply["completed"] as? Int, 2)
        XCTAssertEqual(references, ["o1", "o2"])
        let facts = try XCTUnwrap(reply["steps"] as? [Reply])
        XCTAssertEqual(facts.compactMap { $0["outcome"] as? String }, ["unknown", "unknown"])
        XCTAssertNil(AgentOutput.summarize(reply)["actionReceipts"])
        XCTAssertEqual((reply["actionReceipts"] as? [Reply])?.count, 2)
    }

    func testDirectPasteContinuesOnTheResultFrameWithoutARestoreOperation() throws {
        var references: [String] = []
        let batch = BatchExecution(session: "test") { operation, fields in
            let ref = try XCTUnwrap(fields["reference"] as? String)
            if operation == "batch-inspect" { return try self.fields(ref) }
            XCTAssertEqual(operation, "type")
            references.append(ref)
            var input = self.sent("o\(references.count + 1)")
            var result = try XCTUnwrap(input["result"] as? Reply)
            result["pasteboard"] = [
                "policy": "replace", "restorePending": false, "writeUncertain": false, "ownershipConfirmed": true,
                "transactionID": UUID().uuidString, "sourceObservationID": references.count == 1 ? "o1" : "o2"
            ] as Reply
            input["result"] = result
            return input
        }
        let reply = batch.run(try BatchPlan(Data(form.utf8)), reference: "o1")
        XCTAssertEqual(reply["completed"] as? Int, 2)
        XCTAssertEqual(references, ["o1", "o2"])
    }

    func testFailedOrUnprovenFirstStepStopsWithoutRepeatingOrIgnoringCancellation() throws {
        for failure in ["lost", "lease", "observation", "cancel", "deadline", "other_error"] {
            var calls = 0
            let run = BatchExecution(session: "test", now: { failure == "deadline" && calls > 0 ? 60 : 0 },
                                     cancelled: { failure == "cancel" && calls > 0 }, request: { operation, fields in
                if operation == "batch-inspect" {
                    return try self.fields(try XCTUnwrap(fields["reference"] as? String),
                                           context: failure == "lease" && calls > 0 ? "changed" : "test")
                }
                calls += 1
                if failure == "lost" { return ["ok": false, "outcome": "unknown"] }
                var reply = self.sent("o2")
                if failure == "other_error" { reply["error"] = ["code": "unknown_delivery"] }
                if failure == "observation" { reply.removeValue(forKey: "observation") }
                return reply
            })
            let reply = run.run(try BatchPlan(Data(form.utf8)), reference: "o1")
            XCTAssertEqual(calls, 1, failure)
            XCTAssertEqual(reply["ok"] as? Bool, false, failure)
            XCTAssertNotNil(reply["stopReason"])
            if failure == "lost" || failure == "observation" { XCTAssertNil(reply["observation"]) }
        }
    }

    func testClipboardFinishUsesTheTransactionEvenWithoutValueEcho() throws {
        for scenario in ["no_editors", "uncertain_restore", "ok"] {
            var operations = [String]()
            let run = BatchExecution(session: "test") { operation, fields in
                if operation == "batch-inspect" {
                    let id = try XCTUnwrap(fields["reference"] as? String)
                    return try self.inspect(id, scenario == "no_editors" ? [] : [self.editor("e1", "name")])
                }
                operations.append(operation)
                if operation == "type" { return self.sent("o2", paste: true) }
                XCTAssertEqual(fields["reference"] as? String, "o2")
                XCTAssertEqual(fields["transaction"] as? String, self.token)
                return ["ok": true, "outcome": "completed",
                        "result": ["pasteboardRestoreAcknowledged": scenario != "uncertain_restore",
                                   "afterObservationID": "o3"] as Reply,
                        "observation": ["ok": true, "result": ["observation": "o3"]] as Reply]
            }
            let plan = try BatchPlan(Data(#"[{"op":"type","text":"何"}]"#.utf8))
            let reply = run.run(plan, reference: "o1")
            XCTAssertEqual(operations, ["type", "text-finish"])
            XCTAssertEqual(reply["ok"] as? Bool, scenario != "uncertain_restore")
            let steps = try XCTUnwrap(reply["steps"] as? [Reply])
            XCTAssertEqual((steps.first?["pasteboard"] as? Reply)?["transactionID"] as? String, token)
        }
    }

    func testTapIsSentExactlyOnceEvenWhenTheWaitLabelIsAlreadyPresent() throws {
        let plan = try BatchPlan(Data(#"[{"op":"tap","x":20,"y":200,"until":"Done"}]"#.utf8))
        for visible in ["o1", "o3", "never"] {
            var operations = [String]()
            let run = BatchExecution(session: "test") { operation, fields in
                if operation == "batch-inspect" {
                    let id = try XCTUnwrap(fields["reference"] as? String)
                    return try self.inspect(id, id == visible ? [self.editor("e1", "Done")] : [])
                }
                operations.append(operation)
                if operation == "tap" { return self.sent("o2") }
                return ["ok": true, "result": ["observation": "o\(operations.count + 1)"]]
            }
            let reply = run.run(plan, reference: "o1")
            XCTAssertEqual(reply["ok"] as? Bool, visible == "o3")
            XCTAssertEqual(operations.filter { $0 == "tap" }.count, 1)
            XCTAssertEqual(operations.count, ["o1": 5, "o3": 2, "never": 5][visible])
        }
    }

    func testCancelledOrLateObservationCannotCompleteWait() throws {
        for delay in [0.0, 4.0, 46.0] {
            var finished = false
            var reads = 0
            let run = BatchExecution(session: "test", now: { finished ? delay : 0 },
                                     cancelled: { finished && delay == 0 }, request: { operation, _ in
                reads += 1
                if operation == "observe" {
                    finished = true
                    return ["ok": true, "result": ["observation": "o2"]]
                }
                return try self.inspect(finished ? "o2" : "o1", finished ? [self.editor("e1", "Name")] : [])
            })
            let result = run.run(try BatchPlan(Data(#"[{"op":"wait","label":"Name"}]"#.utf8)), reference: "o1")
            XCTAssertEqual(reads, 2)
            XCTAssertEqual(result["ok"] as? Bool, false)
            XCTAssertNotNil(result["observation"])
        }
    }

    func testRejectsEntireInvalidPlanBeforeExecution() throws {
        let invalid = [
            "[]", "{}", #"[{"op":"wait","label":"x","submit":true}]"#,
            #"[{"op":"tap","x":true,"y":1,"until":"Y"}]"#,
            #"[{"op":"type","field":"e1","before":"","text":"x"}]"#,
            #"[{"op":"type","target":"e1","text":"x"}]"#,
            #"[{"op":"type","mode":"replace","field":"e1","text":"x"}]"#,
            #"[{"op":"tap","target":"e1","x":32,"y":10}]"#,
            #"[{"op":"tap","target":"e1"},{"op":"type","mode":"unknown","text":"x"}]"#,
            #"[{"op":"tap","target":"e0"}]"#,
            form.replacingOccurrences(of: "Wang", with: String(repeating: "x", count: 4097)),
            #"[{"op":"wait","label":"x"},{"op":"tap","x":1,"y":1,"unknown":2}]"#
        ]
        for input in invalid { XCTAssertThrowsError(try BatchPlan(Data(input.utf8))) }
        XCTAssertThrowsError(try BatchPlan(Data(repeating: 32, count: 65537)))
    }
}

extension BatchExecutionTests {
    func testRepeatedEditsWithNoEchoKeepOrderAndUseFreshObservations() throws {
        let inputs = ["A", "A", "B\nC", "", "E", "F", "G", "H", "I", "J"]
        let steps = inputs.map { ["op": "type", "mode": "replace", "text": $0] }
        var dispatched: [String] = []
        let batch = BatchExecution(session: "test") { operation, fields in
            if operation == "batch-inspect" {
                return try self.inspect("o1", [self.editor("e1", "first")], stable: false)
            }
            XCTAssertEqual(operation, "type")
            let index = dispatched.count + 1
            XCTAssertEqual(fields["reference"] as? String, "o\(index)")
            XCTAssertNil(fields["expectedText"])
            XCTAssertEqual(fields["mode"] as? String, "replace")
            dispatched.append(try XCTUnwrap(fields["text"] as? String))
            let next = "o\(index + 1)"
            var reply = self.sent(next)
            var result = try XCTUnwrap(reply["result"] as? Reply)
            result["sourceObservationID"] = "o\(index)"
            reply["result"] = result
            let field = self.editor("e\(index + 1)", "first")
            reply["batchFrame"] = try self.inspect(next, [field], stable: false)["frame"]
            return reply
        }
        let reply = batch.run(try BatchPlan(JSONEncoder().encode(steps)), reference: "o1")
        XCTAssertEqual(dispatched, inputs)
        XCTAssertEqual(reply["completed"] as? Int, inputs.count)
        XCTAssertEqual(reply["ok"] as? Bool, true)
    }

    func testExplicitTapsTrackTheOriginalObjectsAndTypingOnlyUsesTheNewObservation() throws {
        let plan = try BatchPlan(Data("""
        [{"op":"tap","target":"e1"},{"op":"type","text":"Ada"},
         {"op":"tap","target":"e2"},{"op":"type","mode":"append","text":" Lee"}]
        """.utf8))
        var seen: [String] = []
        var inspections = 0
        let run = BatchExecution(session: "test") { operation, fields in
            if operation == "batch-inspect" {
                inspections += 1
                return try self.fields("o1")
            }
            let ref = try XCTUnwrap(fields["reference"] as? String)
            seen.append("\(operation) \(ref)")
            XCTAssertEqual(fields["includeBatchFrame"] as? Bool, true)
            if operation == "tap" {
                XCTAssertEqual(fields["batchKeyboardNext"] as? Bool, true)
            } else {
                XCTAssertNil(fields["batchKeyboardNext"])
                XCTAssertNil(fields["expectedText"])
                XCTAssertEqual(fields["mode"] as? String, seen.count == 2 ? "insert" : "append")
            }
            let next = "o\(seen.count + 1)"
            var reply = self.sent(next)
            var facts = try XCTUnwrap(reply["result"] as? Reply)
            facts["sourceObservationID"] = "o\(seen.count)"
            reply["result"] = facts
            let view = try operation == "tap" ? self.inspect(next, []) : self.fields(next)
            reply["batchFrame"] = view["frame"]
            return reply
        }
        let reply = run.run(plan, reference: "o1")
        XCTAssertEqual(inspections, 1)
        XCTAssertEqual(reply["completed"] as? Int, 4)
        XCTAssertEqual(seen, ["tap o1:e1", "type o2", "tap o3:e7", "type o4"])
    }

    func testCancelOrLostTouchDeliveryLeavesTheTapReceiptAndDoesNotSendKeys() throws {
        let plan = try BatchPlan(Data(#"[{"op":"tap","x":12,"y":40},{"op":"type","text":"x"}]"#.utf8))
        for cancel in [true, false] {
            var actions: [String] = []
            let run = BatchExecution(session: "test", cancelled: { cancel && !actions.isEmpty },
                                     request: { operation, fields in
                if operation == "batch-inspect" { return try self.inspect("o1", []) }
                actions.append(operation)
                XCTAssertEqual(fields["batchKeyboardNext"] as? Bool, true)
                var reply = self.sent("o2")
                if !cancel { reply["error"] = ["code": "unknown_delivery"] }
                return reply
            })
            let reply = run.run(plan, reference: "o1")
            XCTAssertEqual(actions, ["tap"])
            XCTAssertEqual(reply["stopReason"] as? String, cancel ? "batch_cancelled" : "unknown_delivery")
            XCTAssertEqual(reply["automaticReplayAllowed"] as? Bool, false)
            XCTAssertEqual((reply["steps"] as? [Reply])?.first?["op"] as? String, "tap")
        }
    }

    func testUncertainKeyboardDeliveryAfterATapNeverRepeatsEitherAction() throws {
        var actions: [String] = []
        let batch = BatchExecution(session: "test") { operation, fields in
            if operation == "batch-inspect" { return try self.fields("o1") }
            actions.append(operation)
            if operation == "tap" {
                var reply = self.sent("o2")
                reply["batchFrame"] = try self.inspect("o2", [])["frame"]
                return reply
            }
            XCTAssertEqual(fields["reference"] as? String, "o2")
            return ["ok": false, "outcome": "unknown", "error": ["code": "native_input_uncertain"],
                    "result": ["charactersQueued": 1, "writeUncertain": true] as Reply]
        }
        let plan = try BatchPlan(Data("""
        [{"op":"tap","target":"e1"},{"op":"type","text":"xy"},{"op":"tap","target":"e2"}]
        """.utf8))
        let reply = batch.run(plan, reference: "o1")
        XCTAssertEqual(actions, ["tap", "type"])
        XCTAssertEqual(reply["completed"] as? Int, 1)
        XCTAssertEqual(reply["stopReason"] as? String, "native_input_uncertain")
        XCTAssertNil(reply["observation"])
        let receipts = try XCTUnwrap(reply["steps"] as? [Reply])
        XCTAssertEqual(receipts.first?["afterObservationID"] as? String, "o2")
        XCTAssertEqual(receipts.last?["writeUncertain"] as? Bool, true)
        XCTAssertEqual(receipts.last?["charactersQueued"] as? Int, 1)
    }

    func testRetiredObjectNumberIsNotReusedForALaterTap() throws {
        var calls: [String] = []
        let run = BatchExecution(session: "test") { operation, fields in
            if operation == "batch-inspect" { return try self.fields("o1") }
            calls.append(try XCTUnwrap(fields["reference"] as? String))
            var reply = self.sent("o2")
            let replacement = self.editor("e2", "new-lease/last")
            reply["batchFrame"] = try self.inspect("o2", [replacement])["frame"]
            return reply
        }
        let plan = try BatchPlan(Data(#"[{"op":"tap","target":"e1"},{"op":"tap","target":"e2"}]"#.utf8))
        let reply = run.run(plan, reference: "o1")
        XCTAssertEqual(calls, ["o1:e1"])
        XCTAssertEqual(reply["completed"] as? Int, 1)
        XCTAssertEqual(reply["stopReason"] as? String, "batch_target_changed")
    }

    func testMixedPlanDoesNotFoldEqualTapsOrIgnoreFollowingEdits() throws {
        let plan = try BatchPlan(Data("""
        [{"op":"wait","label":"last"},{"op":"tap","x":30,"y":42},
         {"op":"tap","x":30,"y":42,"until":"last"},{"op":"type","text":"new"}]
        """.utf8))
        var actions = [String]()
        let run = BatchExecution(session: "test") { operation, fields in
            let ref = try XCTUnwrap(fields["reference"] as? String)
            if operation == "batch-inspect" { return try self.fields(ref) }
            actions.append("\(operation) \(ref)")
            if operation == "tap" {
                XCTAssertNil(fields["batchKeyboardNext"], "An explicit wait always needs labels.")
                XCTAssertEqual(fields["x"] as? CGFloat, 30)
                XCTAssertEqual(fields["y"] as? CGFloat, 42)
            } else {
                XCTAssertEqual(fields["text"] as? String, "new")
            }
            var reply = self.sent("o\(actions.count + 1)")
            var result = try XCTUnwrap(reply["result"] as? Reply)
            result["sourceObservationID"] = "o\(actions.count)"
            reply["result"] = result
            return reply
        }
        let result = run.run(plan, reference: "o1")
        XCTAssertEqual(actions, ["tap o1", "tap o2", "type o3"])
        XCTAssertEqual(result["completed"] as? Int, 4)
        XCTAssertEqual(result["ok"] as? Bool, true)
    }

    func testReadOnlyWaitNeedsAnyMatchingLabel() throws {
        for same in [true, false] {
            let other = BatchElement(ref: "e2", parent: nil, role: "text_field", label: "Done",
                rect: same ? bounds : ScreenRect(CGRect(x: 20, y: 100, width: 50, height: 50)),
                identity: nil)
            let run = BatchExecution(session: "test") { operation, _ in
                XCTAssertEqual(operation, "batch-inspect")
                return try self.inspect("o1", [self.editor("e1", "Done"), other])
            }
            let result = run.run(try BatchPlan(Data(#"[{"op":"wait","label":"Done"}]"#.utf8)), reference: "o1")
            XCTAssertEqual(result["ok"] as? Bool, true)
            XCTAssertEqual((result["steps"] as? [Reply])?.count, 0)
        }
    }
}

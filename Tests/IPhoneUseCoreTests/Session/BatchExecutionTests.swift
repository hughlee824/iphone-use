import Foundation
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

final class BatchExecutionTests: XCTestCase {
    typealias Reply = [String: Any]
    private let bounds = ScreenRect(CGRect(x: 0, y: 0, width: 390, height: 844))
    private let token = UUID().uuidString
    private let form = """
    [{"op":"type","field":"e1","before":"","text":"Ada"},
     {"op":"type","field":"e2","before":"Lee","text":"Wang"}]
    """

    private func editor(_ ref: String, _ key: String, _ value: String, focus: Bool = false) -> BatchElement {
        BatchElement(ref: ref, parent: nil, role: "text_field", label: key, value: value,
                     rect: bounds, identity: key, focused: focus)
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

    private func fields(_ id: String, value: String = "Ada", context: String = "test") throws -> Reply {
        let editors = [
            editor(id == "o1" ? "e1" : "e4", "first", id == "o1" ? "" : value, focus: id == "o2"),
            editor(id == "o1" ? "e2" : "e7", "last", id == "o3" ? "Wang" : "Lee", focus: id == "o3")
        ]
        return try inspect(id, editors, context: context)
    }

    func testValidatedDistinctEditsRebindToLatestOnlyAndKeepUnknownReceipts() throws {
        var references = [String]()
        let run = BatchExecution(session: "test") { operation, fields in
            let ref = try XCTUnwrap(fields["reference"] as? String)
            if operation == "batch-inspect" { return try self.fields(ref) }
            XCTAssertEqual(operation, "type")
            references.append(ref)
            let action = try DeviceAction(operation: operation, request: fields, allowScreenText: true)
            XCTAssertEqual(action.expectedText, references.count == 1 ? "" : "Lee")
            XCTAssertEqual(action.fields["mode"] as? String, references.count == 1 ? "insert" : "replace")
            return self.sent("o\(references.count + 1)")
        }
        let reply = run.run(try BatchPlan(Data(form.utf8)), reference: "o1")
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(reply["completed"] as? Int, 2)
        XCTAssertEqual(references, ["o1:e1", "o2:e7"])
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
        XCTAssertEqual(references, ["o1:e1", "o2:e7"])
    }

    func testFailedOrUnprovenFirstStepStopsWithoutRepeatingOrIgnoringCancellation() throws {
        for failure in ["lost", "value", "lease", "observation", "cancel", "deadline", "other_error"] {
            var calls = 0
            let run = BatchExecution(session: "test", now: { failure == "deadline" && calls > 0 ? 60 : 0 },
                                     cancelled: { failure == "cancel" && calls > 0 }, request: { operation, fields in
                if operation == "batch-inspect" {
                    return try self.fields(try XCTUnwrap(fields["reference"] as? String),
                                           value: failure == "value" ? "A" : "Ada",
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

    func testClipboardFinishOnlyAfterValueConfirmationAndRestorationRequired() throws {
        for scenario in ["wrong_value", "uncertain_restore", "ok"] {
            var operations = [String]()
            let run = BatchExecution(session: "test") { operation, fields in
                if operation == "batch-inspect" {
                    let id = try XCTUnwrap(fields["reference"] as? String)
                    let value = id == "o1" || scenario == "wrong_value" ? "" : "何"
                    return try self.inspect(id, [self.editor("e1", "name", value, focus: true)])
                }
                operations.append(operation)
                if operation == "type" { return self.sent("o2", paste: true) }
                XCTAssertEqual(fields["reference"] as? String, "o2")
                XCTAssertEqual(fields["transaction"] as? String, self.token)
                return ["ok": true, "outcome": "completed",
                        "result": ["pasteboardRestoreAcknowledged": scenario == "ok",
                                   "afterObservationID": "o3"] as Reply,
                        "observation": ["ok": true, "result": ["observation": "o3"]] as Reply]
            }
            let plan = try BatchPlan(Data(#"[{"op":"type","field":"e1","before":"","text":"何"}]"#.utf8))
            let reply = run.run(plan, reference: "o1")
            XCTAssertEqual(operations, scenario == "wrong_value" ? ["type"] : ["type", "text-finish"])
            XCTAssertEqual(reply["ok"] as? Bool, scenario == "ok")
            let steps = try XCTUnwrap(reply["steps"] as? [Reply])
            XCTAssertEqual((steps.first?["pasteboard"] as? Reply)?["transactionID"] as? String, token)
        }
    }

    func testWaitAfterTapOnlyReadsAndNeverTapsAnExistingLabel() throws {
        let plan = try BatchPlan(Data(#"[{"op":"tap","x":20,"y":200,"until":"Done"}]"#.utf8))
        for visible in ["o1", "o3", "never"] {
            var operations = [String]()
            let run = BatchExecution(session: "test") { operation, fields in
                if operation == "batch-inspect" {
                    let id = try XCTUnwrap(fields["reference"] as? String)
                    return try self.inspect(id, id == visible ? [self.editor("e1", "Done", "")] : [])
                }
                operations.append(operation)
                if operation == "tap" { return self.sent("o2") }
                return ["ok": true, "result": ["observation": "o\(operations.count + 1)"]]
            }
            let reply = run.run(plan, reference: "o1")
            XCTAssertEqual(reply["ok"] as? Bool, visible == "o3")
            XCTAssertEqual(operations.filter { $0 == "tap" }.count, visible == "o1" ? 0 : 1)
            XCTAssertEqual(operations.count, ["o1": 0, "o3": 2, "never": 5][visible])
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
                return try self.inspect(finished ? "o2" : "o1", finished ? [self.editor("e1", "Name", "")] : [])
            })
            let result = run.run(.watch(tap: nil, labels: ["Name"]), reference: "o1")
            XCTAssertEqual(reads, 2)
            XCTAssertEqual(result["ok"] as? Bool, false)
            XCTAssertNotNil(result["observation"])
        }
    }

    func testRejectsEntireInvalidPlanBeforeExecution() throws {
        let invalid = [
            "[]", "{}", #"[{"op":"wait","label":"x","submit":true}]"#,
            #"[{"op":"tap","x":true,"y":1,"until":"Y"}]"#,
            #"[{"op":"type","field":"e1","before":"a","text":"b\n"}]"#,
            form.replacingOccurrences(of: "e2", with: "e1"),
            form.replacingOccurrences(of: "Wang", with: ""),
            form.replacingOccurrences(of: "Wang", with: "Lee"),
            form.replacingOccurrences(of: "Wang", with: String(repeating: "x", count: 4097)),
            "[" + Array(repeating: #"{"op":"wait","label":"x"}"#, count: 9).joined(separator: ",") + "]",
            #"[{"op":"wait","label":"x"},{"op":"tap","x":1,"y":1,"until":"Y"}]"#
        ]
        for input in invalid { XCTAssertThrowsError(try BatchPlan(Data(input.utf8))) }
        XCTAssertThrowsError(try BatchPlan(Data(repeating: 32, count: 65537)))
    }

    func testOneLateReadUsesAttachedProjectionAndNeverReplays() throws {
        let plan = try BatchPlan(Data(#"[{"op":"type","field":"e1","before":"","text":"Ada"}]"#.utf8))
        for scenario in ["late", "wrong", "still_empty", "retired", "stale"] {
            var operations: [String] = []
            let run = BatchExecution(session: "test") { operation, fields in
                operations.append(operation)
                if operation == "batch-inspect" {
                    XCTAssertEqual(fields["reference"] as? String, "o1")
                    return try self.inspect("o1", [self.editor("e1", "first", "", focus: true)])
                }
                if operation == "type" {
                    var reply = self.sent("o2")
                    var facts = try XCTUnwrap(reply["result"] as? Reply)
                    facts["keyboardReleaseQueued"] = true
                    reply["result"] = facts
                    let value = scenario == "wrong" ? "unrelated" : ""
                    let field = self.editor("e8", "first", value, focus: true)
                    reply["batchFrame"] = try self.inspect("o2", [field])["frame"]
                    return reply
                }
                XCTAssertEqual(operation, "observe")
                let field = self.editor("e9", "first", scenario == "still_empty" ? "" : "Ada", focus: true)
                let projected = try self.inspect(scenario == "stale" ? "o2" : "o3", [field],
                                                 context: scenario == "retired" ? "changed" : "test")
                return ["ok": true, "result": ["observation": "o3"], "batchFrame": projected["frame"] as Any]
            }
            let result = run.run(plan, reference: "o1")
            XCTAssertEqual(operations, ["batch-inspect", "type"] + (scenario == "wrong" ? [] : ["observe"]))
            XCTAssertEqual(result["ok"] as? Bool, scenario == "late")
            XCTAssertNil((result["actionReceipts"] as? [Reply])?.first?["batchFrame"])
            XCTAssertNil((result["observation"] as? Reply)?["batchFrame"])
        }
    }

    func testReadOnlyWaitCanShareEquivalentPathsButNotDifferentLocations() {
        for same in [true, false] {
            let other = BatchElement(ref: "e2", parent: nil, role: "text_field", label: "Done", value: "",
                rect: same ? bounds : ScreenRect(CGRect(x: 20, y: 100, width: 50, height: 50)),
                identity: nil, focused: false)
            let run = BatchExecution(session: "test") { operation, _ in
                XCTAssertEqual(operation, "batch-inspect")
                return try self.inspect("o1", [self.editor("e1", "Done", ""), other])
            }
            let result = run.run(.watch(tap: nil, labels: ["Done"]), reference: "o1")
            XCTAssertEqual(result["ok"] as? Bool, same)
            XCTAssertEqual((result["steps"] as? [Reply])?.count, 0)
        }
    }
}

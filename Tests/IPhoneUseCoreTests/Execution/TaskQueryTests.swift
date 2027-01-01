import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskQueryTests: XCTestCase {
    private let query: TaskReply = ["op": "query", "text": "blue"]
    private func editor(_ text: String?, focused: Bool = true) -> TaskElement {
        TaskHarness.row("Search", 60, role: "search_field", value: text, focused: focused)
    }

    func testSubmitUsesReleasedInsertWithoutWaitingForLatePublication() throws {
        let host = try TaskHarness()
        host.replies = try [
            host.reply(host.frame(1, [editor(nil, focused: false)])),
            host.reply(host.frame(2, [editor("")]), source: "o1", facts: ["contactReleaseQueued": true]),
            host.reply(host.frame(3, [editor("")]), source: "o2", facts: ["keyboardReleaseQueued": true]),
            host.reply(host.frame(4, [editor("blue", focused: false)]), source: "o3")
        ]
        let result = try host.run([query])
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "tap", "type", "press"])
        let input = try XCTUnwrap(host.fields.dropFirst(2).first)
        XCTAssertEqual(input["reference"] as? String, "o2")
        XCTAssertEqual(input["mode"] as? String, "insert")
        XCTAssertEqual(input["expectedText"] as? String, "")
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o3")
        XCTAssertEqual(host.fields.last?["expectedText"] as? String, "blue")
        XCTAssertEqual(host.fields.last?["searchSubmission"] as? Bool, true)
    }

    func testQueryEditsResolvedSearchEvenWhenAnOldValueIsPresent() throws {
        let host = try TaskHarness()
        host.replies = try [
            host.reply(host.frame(1, [editor("old")])),
            host.reply(host.frame(2, [editor("old")]), source: "o1", facts: ["keyboardReleaseQueued": true]),
            host.reply(host.frame(3), source: "o2", facts: ["keyboardReleaseQueued": true])
        ]
        let result = try host.run([query])
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "press"])
        XCTAssertEqual(host.fields[1]["mode"] as? String, "replace")
        XCTAssertEqual(host.fields[1]["text"] as? String, "blue")
    }

    func testLiveFilterReplacesExactBeforeButNeverSubmits() throws {
        let host = try TaskHarness()
        host.replies = try [host.reply(host.frame(1, [editor("old")])),
                            host.reply(host.frame(2, [editor("blue")]), source: "o1")]
        var step = query
        step["before"] = "old"
        step["submit"] = false
        let result = try host.run([step])
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type"])
        XCTAssertEqual(host.fields.last?["mode"] as? String, "replace")
        XCTAssertEqual(host.fields.last?["expectedText"] as? String, "old")
    }

    func testSubmitMetadataDoesNotOverrideTheRequestedKeyOrReference() throws {
        let request: TaskReply = ["reference": "o1", "includeTaskFrame": true, "key": "return",
                                  "searchSubmission": true, "expectedText": "blue"]
        let action = try DeviceAction(operation: "press", request: request, allowScreenText: true)
        XCTAssertTrue(action.searchSubmission)
        XCTAssertThrowsError(try DeviceAction(operation: "press", request: request))
        let changes: [TaskReply] = [["key": "escape"], ["includeTaskFrame": false],
                                    ["expectedText": ""], ["fieldRect": "30,40,120,40"]]
        for change in changes {
            let args = request.merging(change) { _, new in new }
            let key = try DeviceAction(operation: "press", request: args, allowScreenText: true)
            XCTAssertEqual(key.fields["key"] as? String, args["key"] as? String)
        }
    }

    func testSearchRebindsOnlyAfterExplicitRefusalWithNoQueuedInput() throws {
        for queued in [false, true] {
            let host = try TaskHarness()
            let facts: TaskReply = ["keyboardReleaseQueued": queued, "rejectedObservationID": "o2"]
            var refusal: TaskReply = ["ok": false, "outcome": queued ? "unknown" : "not_dispatched", "result": facts]
            refusal["error"] = ["code": "stale_observation"]
            host.replies = try [
                host.reply(host.frame(1, [editor("")])), refusal,
                host.reply(host.frame(2, [editor("")])), host.reply(host.frame(3, [editor("blue")]), source: "o2")
            ]
            var filter = query
            filter["submit"] = false
            let result = try host.run([filter])
            XCTAssertEqual(result["ok"] as? Bool, !queued)
            if queued {
                XCTAssertEqual(host.calls, ["batch-inspect", "type"])
            } else {
                XCTAssertEqual(host.calls, ["batch-inspect", "type", "batch-inspect", "type"])
                XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
            }
        }
    }

    func testClipboardIsFinishedOnlyAfterConfirmedOwnedText() throws {
        for owns in [false, true] {
            let host = try TaskHarness()
            let token = UUID().uuidString
            let paste: TaskReply = ["restorePending": true, "writeUncertain": false, "ownershipConfirmed": owns,
                                    "sourceObservationID": "o1", "transactionID": token]
            var finish = try host.reply(host.frame(3, [editor("blue")]), source: "o2",
                                        facts: ["pasteboardRestoreAcknowledged": true])
            finish["ok"] = true
            finish["outcome"] = "completed"
            finish["error"] = nil
            host.replies = try [
                host.reply(host.frame(1, [editor("")])),
                host.reply(host.frame(2, [editor("blue")]), source: "o1", facts: ["pasteboard": paste]), finish
            ]
            var filter = query
            filter["submit"] = false
            let result = try host.run([filter])
            XCTAssertEqual(result["ok"] as? Bool, owns)
            XCTAssertEqual(host.calls, owns ? ["batch-inspect", "type", "text-finish"] : ["batch-inspect", "type"])
            XCTAssertEqual(host.fields.last?["transaction"] as? String, owns ? token : nil)
        }
    }
}

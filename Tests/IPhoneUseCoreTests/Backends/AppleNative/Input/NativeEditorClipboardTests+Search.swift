import XCTest
@testable import IPhoneUseCore

extension NativeEditorClipboardTests {
    private enum Delay { case once, always, changedEditor, changedOwner, disconnected, manual }

    private func checkSearch(_ delay: Delay) throws -> TaskReply {
        let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
        let worker = try editorWorker(search: true)
        let changed = try XCTUnwrap(worker.arguments.last) + ".changed"
        let host = try makeHost(worker, clipboard: clipboard, transport: transport)
        let capture = try host.backend.observe()
        let ref = try XCTUnwrap(host.observations.store(capture)["observation"] as? String)
        let node = try XCTUnwrap(capture.nodes.first { $0.role == "search_field" })
        XCTAssertEqual(node.attributes["textState"] as? String, "empty")
        clipboard.onSnapshot = { [weak clipboard, weak transport] count in
            if count == 6 {
                // The last read of the staged clipboard runs after a successful AX check.
                Thread.sleep(forTimeInterval: 0.52)
                if delay == .changedEditor {
                    XCTAssertTrue(FileManager.default.createFile(atPath: changed, contents: Data()))
                }
                if delay == .disconnected { transport?.diagnostics = ["errorCode": "native_connection_lost"] }
            }
            if count == 7 && delay == .changedOwner { clipboard?.count += 1 }
            if count == 8 && delay == .always { Thread.sleep(forTimeInterval: 0.52) }
        }
        let reply = try issue(host, "type-with-method", [
            "reference": ref + ":" + node.ref, "text": "夏", "mode": "insert", "textMethod": "paste",
            "expectedText": "", "includeTaskFrame": true, "taskSearchEdit": delay != .manual
        ])
        let facts = try XCTUnwrap(reply["result"] as? TaskReply)
        XCTAssertEqual(clipboard.writes, 1)
        if delay == .once {
            XCTAssertEqual(facts["pasteShortcutQueued"] as? Bool, true)
            XCTAssertEqual(transport.reports.count, 3)
            XCTAssertEqual(clipboard.snapshots, 8)
        } else {
            XCTAssertEqual(reply["outcome"] as? String, "not_dispatched")
            XCTAssertTrue(transport.reports.isEmpty)
            XCTAssertNil(facts["pasteShortcutQueued"])
            XCTAssertLessThanOrEqual(clipboard.snapshots, 8)
        }
        return reply
    }

    func testSearchRenewsOnlyTheReadWithinTheTwoExistingPhases() throws {
        let reply = try checkSearch(.once)
        let facts = try XCTUnwrap(reply["result"] as? TaskReply)
        let stages = try XCTUnwrap(facts["preInputChecks"] as? [TaskReply])
        XCTAssertEqual(stages.compactMap { $0["stage"] as? String },
                       ["before_clipboard", "after_clipboard", "after_clipboard"])
        let ages = stages.compactMap { $0["focusAgeBeforeDispatchMs"] as? Double }
        XCTAssertGreaterThan(try XCTUnwrap(ages.first), 500)
        XCTAssertLessThanOrEqual(try XCTUnwrap(ages.last), 500)
        XCTAssertEqual((facts["inputTiming"] as? TaskReply)?["capturePhases"] as? Int, 2)
        XCTAssertTrue(stages.allSatisfy { $0["sameTextResponderConfirmed"] as? Bool == true })
    }

    func testSecondExpiryAndNonDelegatedInputRemainRefusals() throws {
        for delay in [Delay.always, .manual] {
            let reply = try checkSearch(delay)
            XCTAssertEqual((reply["error"] as? TaskReply)?["code"] as? String, "native_keyboard_focus_unverified")
            let checks = (reply["result"] as? TaskReply)?["preInputChecks"] as? [TaskReply]
            XCTAssertEqual(checks?.count, delay == .manual ? 2 : 3)
        }
    }

    func testRenewalCannotSwitchEditorsClipboardsOrConnections() throws {
        for delay in [Delay.changedEditor, .changedOwner, .disconnected] { _ = try checkSearch(delay) }
    }

    func testInvalidTimestampOrNewBudgetNeverAuthorizesRenewal() throws {
        var timing = try NativeInputTiming(captured: 9, now: 10, policy: .keyboard)
        let first = try timing.captureBudget(now: 10)
        try first.beginValidation(now: 10, source: NativeCaptureBudget.focusSource)
        first.focusCheckUptime = 11
        XCTAssertFalse(timing.needsFreshFocus(first, now: 12))
        let second = try timing.captureBudget(now: 12)
        try second.beginValidation(now: 12, source: NativeCaptureBudget.focusSource)
        for time in [nil, 11.9, 15, .infinity, .nan] as [TimeInterval?] {
            second.focusCheckUptime = time
            XCTAssertFalse(timing.needsFreshFocus(second, now: 13))
            XCTAssertThrowsError(try timing.checkBeforeDispatch(now: 13))
        }
        second.focusCheckUptime = 12
        XCTAssertFalse(timing.needsFreshFocus(first, now: 13))
        XCTAssertFalse(timing.needsFreshFocus(second, now: 12.5))
        XCTAssertTrue(timing.needsFreshFocus(second, now: 12.501))
        XCTAssertFalse(timing.needsFreshFocus(second, now: 20))
        XCTAssertThrowsError(try timing.captureBudget(now: 13))
    }
}

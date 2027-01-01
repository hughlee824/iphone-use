import XCTest
@testable import IPhoneUseCore

extension NativeEditorClipboardTests {
    private func candidateInterruption(_ fault: String, text: String = "中", expected: String) throws -> TaskReply {
        let transport = KeyboardTransport(), board = TouchPasteTestIO()
        let worker = try numberedWindow(fault == "full" ? "missing" : "match", duringComposition: """
            fault = '\(fault)'
            if (first or fault == 'twice') and (not scoped if fault == 'full' else scoped):
                if fault == 'snapshot':
                    value['rootStable'] = False
                else:
                    emit(dict(event='closed', error='private failure detail', errorKind='failure',
                              axFailure=dict(stage='ax.keyboard_visibility', reason='service_failed'),
                              cleanup=dict(connectionClosed=True, tunnelClosed=True)))
                    break
            if not first:
                if fault == 'focus': value['textResponder']['objectID'] = '2'
                if fault == 'screen': value['display']['displayID'] = 2
                if fault == 'app': tree['attributes']['3003'] = 'other.app'
                if fault == 'committed': children[0]['attributes']['2006'] = '中'
            """)
        let host = try makeHost(worker, clipboard: board, transport: transport)
        let source = try host.backend.observe()
        let ref = try XCTUnwrap(host.observations.store(source)["observation"] as? String)
        let flag = try XCTUnwrap(worker.arguments.last) + ".typing"
        transport.onSend = { [weak transport] in
            transport?.onSend = nil
            XCTAssertTrue(FileManager.default.createFile(atPath: flag, contents: Data()))
        }
        let reply = try issue(host, "type", ["reference": ref, "mode": "insert", "text": text])
        let facts = try XCTUnwrap(reply["result"] as? TaskReply)
        let keys = try NativeKeyboard.keys(for: expected, mode: "insert")
        XCTAssertEqual(transport.reports.count, keys.count * 2, fault)
        for (report, key) in zip(transport.reports.enumerated().filter({ $0.offset.isMultiple(of: 2) }), keys) {
            XCTAssertEqual(report.element.prefix(31), NativeKeyboard.report(key, timestamp: 0).prefix(31), fault)
        }
        XCTAssertEqual(board.writes, 0)
        XCTAssertEqual(facts["charactersQueued"] as? Int, keys.count)
        XCTAssertFalse(String(describing: facts).contains("private failure detail"))
        return facts
    }

    func testCandidateRecoveryContinuesOnTheNewLeaseWithoutReplayingSpelling() throws {
        for fault in ["service", "snapshot", "full"] {
            let facts = try candidateInterruption(fault, text: "中1中",
                                                 expected: fault == "full" ? "zhong61zhong6" : "zhong41zhong4")
            XCTAssertEqual(facts["transportStatus"] as? String, "sent")
            XCTAssertEqual((facts["composition"] as? TaskReply)?["selections"] as? Int, 2)
            let timing = try XCTUnwrap(facts["keyboardTiming"] as? TaskReply)
            let diagnostics = try XCTUnwrap(timing["candidateRecovery"] as? TaskReply)
            let faultInfo = try XCTUnwrap(diagnostics["firstFailure"] as? TaskReply)
            XCTAssertEqual(faultInfo["stage"] as? String, fault == "snapshot" ? "ax.capture" : "ax.keyboard_visibility")
            XCTAssertEqual((diagnostics["reconnect"] as? TaskReply)?["outcome"] as? String, "succeeded")
        }
    }

    func testCandidateRecoveryRespectsCommittedTextAndChangedFocusOrDisplay() throws {
        let completed = try candidateInterruption("committed", expected: "zhong")
        XCTAssertEqual(completed["transportStatus"] as? String, "sent")
        XCTAssertEqual((completed["composition"] as? TaskReply)?["selections"] as? Int, 0)
        for fault in ["focus", "screen", "app", "twice"] {
            let facts = try candidateInterruption(fault, expected: "zhong")
            XCTAssertEqual(facts["transportStatus"] as? String, "uncertain")
            XCTAssertEqual((facts["composition"] as? TaskReply)?["selections"] as? Int, 0)
            let timing = try XCTUnwrap(facts["keyboardTiming"] as? TaskReply)
            let diagnostics = try XCTUnwrap(timing["candidateRecovery"] as? TaskReply)
            let reconnect = try XCTUnwrap(diagnostics["reconnect"] as? TaskReply)
            XCTAssertEqual(reconnect["outcome"] as? String, fault == "twice" ? "failed" : "succeeded")
        }
    }
}

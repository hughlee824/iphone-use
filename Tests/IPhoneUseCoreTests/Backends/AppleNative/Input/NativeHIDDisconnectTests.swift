import XCTest
@testable import IPhoneUseCore

final class NativeHIDDisconnectTests: XCTestCase, ObservationWorkerFixture {
    let channel = TouchChannel()

    func makeHost(touchPaste: TouchPasteSession? = nil, reader: AXPReader? = nil,
                  screenshots: (source: Data, checked: Data)? = nil, initial: Bool = true, locked: Bool = false,
                  onCapture: @escaping () -> Void = {}) throws -> SessionHost {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let paths = SessionPaths(directory: root.appendingPathComponent("session"))
        try SessionPaths.secureDirectory(paths.directory)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let config = HostConfiguration(session: "s" + String(repeating: "d", count: 32),
                                       device: "test", xctestrun: "", idleTimeoutSeconds: 180, backend: "apple-native")
        let backend = AppleDeviceBackend(config: config, paths: paths, axpReader: reader)
        let display: [String: Any] = [
            "backlightState": "activeOn",
            "displays": [["primary": true, "displayId": 1, "bounds": [[0, 0], [390, 844]], "pointScale": 1,
                          "currentOrientation": "rot0", "nativeOrientation": "rot0"]]
        ]
        let cli = AppleDeviceCLI(device: config.device, cancellation: backend.cancellation) { arguments in
            arguments.last == "lockState" ? ["passcodeRequired": locked] : display
        }
        var png = try (screenshots?.source ?? screenPNG()).base64EncodedString()
        cli.nativeScreenshot = NativeScreenshotReader(device: config.device, read: { _ in
            onCapture()
            return ["displayBefore": display, "display": display, "png": png]
        })
        backend.cli = cli
        let hid = NativeHIDAdapter(transport: AppleServiceTransport(channel: channel),
                                   cancellation: backend.cancellation)
        try hid.prepare()
        backend.hid = hid
        let host = SessionHost(config: config, paths: paths, backend: backend, touchPaste: touchPaste)
        if initial { _ = try host.observations.store(reader == nil ? backend.capture() : backend.observe()) }
        if let screenshots { png = screenshots.checked.base64EncodedString() }
        return host
    }

    func run(_ host: SessionHost, _ operation: String, fields: [String: Any] = [:]) throws -> [String: Any] {
        var request: [String: Any] = [
            "id": UUID().uuidString, "op": operation, "version": 1, "session": host.config.session
        ]
        if operation == "tap" { request.merge(["reference": "o1", "x": 100, "y": 200]) { _, new in new } }
        request.merge(fields) { _, new in new }
        let admission = HostRequest(request, config: host.config) { _, _ in XCTFail("Unexpected rejection") }
        XCTAssertTrue(admission.validate())
        let execution = HostRequestExecution(host: host, admission: admission)
        execution.run()
        return execution.response
    }

    private func checkRecovery(_ response: [String: Any], code: String = "native_hid_disconnected") throws {
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        XCTAssertEqual(result["controlAvailable"] as? Bool, false)
        XCTAssertEqual(result["controlErrorCode"] as? String, code)
        let recovery = try XCTUnwrap(result["recovery"] as? [String: Any])
        XCTAssertEqual(recovery["nextAction"] as? String, "reconnect_and_observe")
        XCTAssertEqual(recovery["requiresReconnect"] as? Bool, true)
        XCTAssertEqual(recovery["automaticReplayAllowed"] as? Bool, false)
    }

    func testTouchPasteDisconnectKeepsStagingFactsAndGivesOneRecoveryInstruction() throws {
        let clipboard = TouchPasteTestIO(), original = clipboard.items
        let stage = TouchPasteSession(policy: .preserve) { .init(pasteboardIO: clipboard, close: { true }) }
        let host = try makeHost(touchPaste: stage)
        clipboard.onSnapshot = { [channel] number in
            if number == 3 { channel.diagnostics = ["errorCode": "native_connection_lost"] }
        }
        let reply = try run(host, "type-with-method", fields: [
            "reference": "o1", "mode": "insert", "textMethod": "touch-paste", "text": "测试"
        ])
        try checkRecovery(reply)
        XCTAssertEqual(reply["outcome"] as? String, "prepared")
        let facts = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertEqual(facts["textInserted"] as? Bool, false)
        XCTAssertEqual(facts["inputReportsSent"] as? Int, 0)
        XCTAssertTrue(channel.reports.isEmpty)
        let board = try XCTUnwrap(facts["pasteboard"] as? [String: Any])
        XCTAssertTrue(stage.owns(try XCTUnwrap(board["transactionID"] as? String)))
        XCTAssertEqual(clipboard.writes, 1)
        let instruction = try XCTUnwrap(facts["nextStep"] as? String)
        XCTAssertEqual(instruction, (facts["recovery"] as? [String: Any])?["message"] as? String)
        XCTAssertFalse(instruction.contains("long-press"))
        let envelope = SessionClient.observing(session: host.config.session, action: reply) {
            XCTFail("Use the attached observation")
            return [:]
        }
        let summary = try XCTUnwrap(AgentOutput.summarize(envelope)["agentSummary"] as? [String: Any])
        XCTAssertEqual(summary["nextStep"] as? String, "reconnect_and_observe")
        XCTAssertTrue((summary["recoveryHint"] as? String)?.contains(instruction) == true)
        XCTAssertEqual(summary["automaticReplayAllowed"] as? Bool, false)
        XCTAssertEqual(stage.close()["pasteboardRestoreAcknowledged"] as? Bool, true)
        XCTAssertEqual(clipboard.items, original)
    }

    func testTouchPasteOnlySuggestsLongPressWhenControlIsAvailable() throws {
        for available in [true, false] {
            let stage = TouchPasteSession { .init(pasteboardIO: TouchPasteTestIO(), close: { true }) }
            let control = NativeControlStatus.resolve(
                hid: available ? .ready : .unprepared, media: [:], closing: false,
                startupCode: nil, startupError: nil, requiresMedia: false)
            var reply: [String: Any] = [
                "ok": true, "outcome": "prepared", "result": try stage.stage("text", observation: "o1")
            ]
            NativeRecovery.enrich(&reply, control: control.result)
            let facts = try XCTUnwrap(reply["result"] as? [String: Any])
            let instruction = try XCTUnwrap(facts["nextStep"] as? String)
            XCTAssertEqual(instruction.contains("long-press"), available)
            let summary = try XCTUnwrap(AgentOutput.summarize(reply)["agentSummary"] as? [String: Any])
            XCTAssertEqual(summary["nextStep"] as? String,
                           available ? "inspect_then_touch_paste_and_verify_before_text_finish" : "resolve_error")
            XCTAssertEqual(stage.close()["pasteboardRestoreAcknowledged"] as? Bool, true)
        }
    }

    func testIdleTerminationDisablesControlButKeepsObservationAndDoesNotPoll() throws {
        let host = try makeHost()
        XCTAssertEqual(try host.backend.status()["controlAvailable"] as? Bool, true)
        channel.diagnostics = ["connectionPresent": true, "errorCode": "native_connection_lost",
                               "terminalEventAgeSeconds": 0.0]
        let status = try host.backend.status()
        try checkRecovery(["result": status])
        try checkRecovery(["result": host.backend.recoveryStatus()])
        XCTAssertEqual(status["hidState"] as? String, "disconnected")
        let capabilities = try XCTUnwrap(status["capabilities"] as? [String: Bool])
        for key in ["tap", "swipe", "text", "press", "home"] { XCTAssertEqual(capabilities[key], false) }
        XCTAssertEqual(capabilities["screenshot"], true)
        for operation in ["tap", "text-prepare"] {
            let reply = try run(host, operation)
            try checkRecovery(reply)
            XCTAssertEqual(reply["outcome"] as? String, "not_dispatched")
            _ = SessionClient.observing(session: host.config.session, action: reply) {
                XCTFail("Must not recapture on rejected control")
                return [:]
            }
        }
        let observed = try run(host, "observe")
        XCTAssertEqual(observed["ok"] as? Bool, true)
        try checkRecovery(observed)
        XCTAssertEqual((observed["result"] as? [String: Any])?["observation"] as? String, "o2")
        XCTAssertEqual(channel.requests, 1)
        XCTAssertTrue(channel.reports.isEmpty)
    }

    func testLostInventoryReplyIsNotAnUncertainTap() throws {
        let host = try makeHost()
        channel.failLookup = true
        let reply = try run(host, "tap")
        try checkRecovery(reply)
        XCTAssertEqual(reply["outcome"] as? String, "not_dispatched")
        XCTAssertEqual((reply["error"] as? [String: Any])?["code"] as? String, "native_hid_inventory_failed")
        XCTAssertEqual(reply["requiresObservation"] as? Bool, false)
        XCTAssertEqual(channel.requests, 2)
        XCTAssertTrue(channel.reports.isEmpty)
        XCTAssertEqual(channel.cancellations, 1)
    }

    func testDisconnectDuringVisualCheckRejectsBeforeContact() throws {
        let host = try makeHost { [channel] in
            if channel.requests == 2 {
                channel.diagnostics = ["errorCode": "native_connection_lost"]
            }
        }
        let reply = try run(host, "tap")
        try checkRecovery(reply)
        XCTAssertEqual(reply["outcome"] as? String, "not_dispatched")
        XCTAssertEqual(channel.requests, 2)
        XCTAssertTrue(channel.reports.isEmpty)
    }

    func testTerminalEventDuringPostActionCapturePreservesSentTap() throws {
        let host = try makeHost { [channel] in
            if channel.reports.count == 2 {
                channel.diagnostics = ["errorCode": "native_connection_lost", "connectionPresent": true]
            }
        }
        let reply = try run(host, "tap")
        try checkRecovery(reply)
        XCTAssertEqual(reply["outcome"] as? String, "unknown")
        XCTAssertEqual((reply["result"] as? [String: Any])?["transportStatus"] as? String, "sent")
        XCTAssertEqual((reply["observation"] as? [String: Any])?["ok"] as? Bool, true)
        XCTAssertEqual(channel.reports.count, 2)
    }

    func testLostReleaseAfterButtonRecheckKeepsPixelAndAXEvidence() throws {
        let reader = try worker(behavior: """
            attrs = {'2001':'Next', '2003':dict(x=0,y=0,width=48,height=48), '2004':1,
                     '2025':True, '3003':'test.app', '5003':'UIButton', '5004':'UIControl'}
            button = dict(pid=4, objectID='1', application=False)
            value = dict(version=1, deviceID=device, display=dict(x=0,y=0,width=390,height=844,displayID=1))
            if command['op'] == 'tapPoint':
                assert count == 2
                value['tapHit'] = dict(button, attributes=attrs, **command['point'])
            else:
                child = dict(element=button, attributes=attrs, children=[], childCount=0)
                tree = dict(element=dict(pid=4, objectID='2', application=True), attributes={'3003':'test.app'},
                            children=[child], childCount=1)
                value.update(tree=tree, rootStable=True, selectionStable=True, startedAt=time.time(),
                             finishedAt=time.time(), supplementalElements=[], visibilityCoverage='semantic_candidates',
                             collectionStrategy='full_tree_candidate_visibility_keyboard_batch_v1',
                             candidateCount=1, keyboardBatchedCandidateCount=0)
            emit({'event':'result','id':command['id'],'value':value})
            continue
            """.replacingOccurrences(of: "\n", with: "\n    "))
        // Clipping at (16, 16) makes the guard crop exactly 48 x 48, with no resampling.
        let stripe: [(CGRect, [UInt8])] = [(CGRect(x: 8, y: 0, width: 16, height: 48), [0, 0, 0])]
        let source = try screenPNG(patches: stripe)
        let checked = try screenPNG(patches: stripe + [
            (CGRect(x: 8, y: 10, width: 1, height: 12), [20, 20, 20]),
            (CGRect(x: 24, y: 10, width: 1, height: 12), [235, 235, 235])
        ])
        let host = try makeHost(reader: AXPReader(persistent: reader), screenshots: (source, checked))
        channel.failRelease = true
        let reply = try run(host, "tap", fields: ["x": 16, "y": 16])
        try checkRecovery(reply, code: "native_release_uncertain")
        XCTAssertEqual(reply["outcome"] as? String, "unknown")
        XCTAssertEqual(reply["requiresObservation"] as? Bool, true)
        XCTAssertEqual((reply["error"] as? [String: Any])?["code"] as? String, "native_input_uncertain")
        XCTAssertEqual(channel.reports.map { $0[3] }, [0xc2, 2])
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertEqual((result["cleanup"] as? [String: Any])?["releaseUncertain"] as? Bool, true)
        XCTAssertEqual(result["preInputCaptures"] as? Int, 1)
        let comparison = try XCTUnwrap(result["screenGuard"] as? [String: Any])
        XCTAssertEqual(comparison["regionChanges"] as? [Double], [24.0 / 2304])
        XCTAssertEqual(comparison["diagnosticOnlyRegions"] as? [Int], [0])
        XCTAssertEqual((comparison["tapRecheck"] as? [String: Any])?["matched"] as? Bool, true)
        let checks = try XCTUnwrap(result["preInputChecks"] as? [[String: Any]])
        XCTAssertEqual(checks.compactMap { $0["stage"] as? String }, ["before_input"])
        XCTAssertEqual((checks.first?["tapRecheck"] as? [String: Any])?["reason"] as? String, "same_button")
    }

    func testLostReleaseReplyPreservesUncertaintyAndAttachedObservation() throws {
        let host = try makeHost()
        channel.failRelease = true
        let reply = try run(host, "tap")
        try checkRecovery(reply, code: "native_release_uncertain")
        XCTAssertEqual(reply["outcome"] as? String, "unknown")
        XCTAssertEqual(reply["requiresObservation"] as? Bool, true)
        XCTAssertEqual(channel.reports.map { $0[3] }, [0xc2, 2])
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertEqual((result["cleanup"] as? [String: Any])?["releaseUncertain"] as? Bool, true)
        let envelope = SessionClient.observing(session: host.config.session, action: reply) {
            XCTFail("Use the attached observation")
            return [:]
        }
        let presented = AgentOutput.summarize(envelope)
        XCTAssertEqual((presented["observation"] as? [String: Any])?["ok"] as? Bool, true)
        let summary = try XCTUnwrap(presented["agentSummary"] as? [String: Any])
        XCTAssertEqual(summary["nextStep"] as? String, "reconnect_and_observe")
        XCTAssertEqual(summary["outcome"] as? String, "unknown")
        XCTAssertEqual(summary["automaticReplayAllowed"] as? Bool, false)
    }
}

import XCTest
@testable import IPhoneUseCore

final class NativeEditorClipboardTests: XCTestCase, ObservationWorkerFixture {
    func testDisconnectDuringFinalClipboardCheckPreventsWriteWithOrWithoutFocusTap() throws {
        for switchEditor in [false, true] {
            let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
            let original = clipboard.items
            let host = try makeHost(editorWorker(), clipboard: clipboard, transport: transport)
            clipboard.onSnapshot = { [weak transport] number in
                if number == 2 { transport?.diagnostics = ["errorCode": "native_connection_lost"] }
            }
            let reply = try paste(host, switchEditor: switchEditor)
            let facts = try XCTUnwrap(reply["result"] as? [String: Any])
            XCTAssertEqual(reply["outcome"] as? String, switchEditor ? "unknown" : "not_dispatched")
            XCTAssertEqual(facts["controlErrorCode"] as? String, "native_hid_disconnected")
            XCTAssertEqual(transport.destinations, switchEditor ? [987, 987] : [])
            XCTAssertEqual(clipboard.snapshots, 2)
            XCTAssertEqual(clipboard.writes, 0)
            XCTAssertEqual(clipboard.items, original)
            let board = try XCTUnwrap((host.backend as? AppleDeviceBackend)?.pasteboard)
            XCTAssertNil(board.status["transactionID"])
            XCTAssertEqual(board.status["restorePending"] as? Bool, false)
        }
    }

    func testDisconnectDuringTextFinishPreservesRestorationAndObservation() throws {
        let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
        let original = clipboard.items
        let host = try makeHost(editorWorker(), clipboard: clipboard, transport: transport)
        let pasteResult = try XCTUnwrap(paste(host)["result"] as? [String: Any])
        XCTAssertEqual(pasteResult["pasteShortcutQueued"] as? Bool, true)
        let pending = try XCTUnwrap(pasteResult["pasteboard"] as? [String: Any])
        let transaction = try XCTUnwrap(pending["transactionID"] as? String)
        let reference = try XCTUnwrap(host.observations.currentID)
        let sent = transport.destinations
        clipboard.onRead = { [weak transport] in transport?.diagnostics = ["errorCode": "native_connection_lost"] }
        let reply = try issue(host, "text-finish", ["reference": reference, "transaction": transaction])
        let facts = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertEqual(reply["ok"] as? Bool, true)
        XCTAssertEqual(reply["outcome"] as? String, "completed")
        XCTAssertEqual((reply["observation"] as? [String: Any])?["ok"] as? Bool, true)
        XCTAssertEqual(facts["pasteboardRestoreAcknowledged"] as? Bool, true)
        XCTAssertEqual(clipboard.items, original)
        XCTAssertEqual(clipboard.writes, 2)
        XCTAssertEqual(transport.destinations, sent)
        XCTAssertEqual(facts["controlAvailable"] as? Bool, false)
        XCTAssertEqual(facts["controlErrorCode"] as? String, "native_hid_disconnected")
        let recovery = try XCTUnwrap(facts["recovery"] as? [String: Any])
        XCTAssertEqual(recovery["nextAction"] as? String, "reconnect_and_observe")
        XCTAssertEqual(recovery["automaticReplayAllowed"] as? Bool, false)
    }

    func testDisconnectAfterFocusTapDoesNotReportWholeActionAsUnsent() throws {
        try checkDisconnect(afterClipboard: false)
    }

    func testDisconnectAfterClipboardWriteRetainsTransactionWithoutSendingKeys() throws {
        try checkDisconnect(afterClipboard: true, switchEditor: false)
        try checkDisconnect(afterClipboard: true)
    }

    func testInterruptedClearWithPartialAXDoesNotRepeatDelete() throws {
        let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
        let reader = try editorWorker()
        let partial = try XCTUnwrap(reader.arguments.last) + ".partial"
        let host = try makeHost(reader, clipboard: clipboard, transport: transport)
        let source = try host.backend.observe()
        let ref = try XCTUnwrap(host.observations.store(source)["observation"] as? String)
        transport.onSend = { [weak transport] in
            // Select All reached key-up. Lose the reply to Delete and degrade the next AX read.
            if transport?.reports.count == 3 {
                XCTAssertTrue(FileManager.default.createFile(atPath: partial, contents: Data()))
                transport?.diagnostics = ["errorCode": "native_connection_lost"]
                transport?.failSend = true
            }
        }
        let reply = try issue(host, "type", ["reference": ref, "mode": "replace", "text": ""])
        let envelope = SessionClient.observing(session: host.config.session, action: reply) {
            XCTFail("Use the attached partial observation")
            return [:]
        }
        let summary = try XCTUnwrap(AgentOutput.summarize(envelope)["agentSummary"] as? [String: Any])
        let observation = try XCTUnwrap(envelope["observation"] as? [String: Any])
        XCTAssertEqual((observation["result"] as? [String: Any])?["axStatus"] as? String, "partial")
        XCTAssertEqual(summary["outcome"] as? String, "unknown")
        XCTAssertEqual(summary["nextStep"] as? String, "reconnect_and_observe")
        XCTAssertEqual(summary["automaticReplayAllowed"] as? Bool, false)
        XCTAssertEqual(clipboard.writes, 0)
        let expected: [[UInt8]] = [[0xe3], [0xe3, 0x04], [], [0x2a], []]
        XCTAssertEqual(transport.reports.map { Array($0.prefix(31)) },
                       expected.map { Array(NativeKeyboard.report($0, timestamp: 0).prefix(31)) })
    }

    private func checkDisconnect(afterClipboard: Bool, switchEditor: Bool = true) throws {
        let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
        let host = try makeHost(editorWorker(), clipboard: clipboard, transport: transport)
        if afterClipboard {
            clipboard.onRead = { [weak clipboard, weak transport] in
                if clipboard?.writes == 1 { transport?.diagnostics = ["errorCode": "native_connection_lost"] }
            }
        } else {
            transport.onSend = { [weak transport] in
                if transport?.destinations.count == 2 {
                    transport?.diagnostics = ["errorCode": "native_connection_lost"]
                }
            }
        }
        let reply = try paste(host, switchEditor: switchEditor)
        let facts = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertEqual(reply["outcome"] as? String, switchEditor ? "unknown" : "not_dispatched")
        XCTAssertEqual(reply["requiresObservation"] as? Bool, true)
        XCTAssertEqual(facts["focusTapQueued"] as? Bool == true, switchEditor)
        XCTAssertEqual(facts["controlErrorCode"] as? String, "native_hid_disconnected")
        XCTAssertEqual(transport.destinations, switchEditor ? [987, 987] : [])
        XCTAssertEqual(clipboard.writes, afterClipboard ? 1 : 0)
        if afterClipboard {
            let error = try XCTUnwrap(reply["error"] as? [String: Any])
            XCTAssertEqual(error["code"] as? String, "native_keyboard_unavailable")
            XCTAssertEqual(error["message"] as? String, facts["controlError"] as? String)
            let recovery = try XCTUnwrap(facts["recovery"] as? [String: Any])
            XCTAssertEqual(recovery["nextAction"] as? String, "reconnect_and_observe")
            XCTAssertEqual(recovery["automaticReplayAllowed"] as? Bool, false)
            let pending = try XCTUnwrap(facts["pasteboard"] as? [String: Any])
            XCTAssertEqual(pending["restorePending"] as? Bool, true)
            XCTAssertNotNil(pending["transactionID"] as? String)
            XCTAssertEqual(facts["pasteShortcutQueued"] as? Bool, false)
        }
    }

    func testRecordChangeAfterClipboardWriteStopsPasteAndRetainsFocusTap() throws {
        let reader = try editorWorker()
        let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
        let staged = try XCTUnwrap(reader.arguments.last) + ".staged"
        clipboard.onRead = { [weak clipboard] in
            if clipboard?.writes == 1 {
                XCTAssertTrue(FileManager.default.createFile(atPath: staged, contents: Data()))
            }
        }
        let host = try makeHost(reader, clipboard: clipboard, transport: transport)
        let reply = try paste(host)
        XCTAssertEqual(reply["outcome"] as? String, "unknown")
        XCTAssertEqual(reply["requiresObservation"] as? Bool, true)
        XCTAssertEqual((reply["error"] as? [String: Any])?["code"] as? String, "native_keyboard_focus_unverified")
        let facts = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertEqual(facts["focusTapQueued"] as? Bool, true)
        XCTAssertEqual(transport.destinations, [987, 987]) // Touch down and up only, no keyboard reports.
        let checks = try XCTUnwrap(facts["preInputChecks"] as? [[String: Any]])
        XCTAssertEqual(checks.compactMap { $0["stage"] as? String },
                       ["before_focus_tap", "before_clipboard", "after_clipboard"])
        XCTAssertEqual(checks.compactMap { $0["sameTextResponderConfirmed"] as? Bool }, [true, true])
        let contexts = checks.compactMap { $0["editorContext"] as? [String: Any] }
        XCTAssertEqual(contexts.compactMap { $0["changed"] as? Int }, [0, 0, 1])
        XCTAssertEqual(contexts.compactMap { $0["accepted"] as? Bool }, [true, true, false])
        XCTAssertEqual(clipboard.writes, 1)
        let pending = try XCTUnwrap(facts["pasteboard"] as? [String: Any])
        XCTAssertEqual(pending["restorePending"] as? Bool, true)
        XCTAssertEqual(pending["ownershipConfirmed"] as? Bool, true)
        XCTAssertNotNil(pending["transactionID"] as? String)
    }

    private func paste(_ host: SessionHost, switchEditor: Bool = true) throws -> [String: Any] {
        let capture = try host.backend.observe()
        let ref = try XCTUnwrap(host.observations.store(capture)["observation"] as? String)
        return try issue(host, "type-with-method", [
            "reference": switchEditor ? ref + ":e3" : ref, "mode": "insert", "text": "测试", "textMethod": "paste"
        ])
    }

    func issue(_ host: SessionHost, _ operation: String, _ fields: [String: Any]) throws -> [String: Any] {
        var payload: [String: Any] = [
            "id": UUID().uuidString, "op": operation, "version": 1, "session": host.config.session
        ]
        payload.merge(fields) { _, new in new }
        let request = HostRequest(payload, config: host.config) { _, _ in XCTFail("Unexpected request rejection") }
        XCTAssertTrue(request.validate(), "Expected a valid text request")
        let execution = HostRequestExecution(host: host, admission: request)
        execution.run()
        return execution.response
    }

    func makeHost(_ reader: NativeObservationWorker, clipboard: TouchPasteTestIO,
                  transport: KeyboardTransport, policy: NativeTextPasteboard.Policy = .preserve,
                  screenshot: (() -> Data)? = nil) throws -> SessionHost {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try SessionPaths.secureDirectory(root)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let paths = SessionPaths(directory: root.appendingPathComponent("session"))
        try SessionPaths.secureDirectory(paths.directory)
        let config = HostConfiguration(session: "s" + String(repeating: "b", count: 32), device: reader.device,
                                       xctestrun: "unused", idleTimeoutSeconds: 180, backend: "apple-native")
        let backend = AppleDeviceBackend(config: config, paths: paths, axpReader: AXPReader(persistent: reader))
        let display: [String: Any] = [
            "backlightState": "activeOn",
            "displays": [["primary": true, "displayId": 1, "bounds": [[0, 0], [390, 844]], "pointScale": 1,
                          "currentOrientation": "rot0", "nativeOrientation": "rot0"]]
        ]
        let cli = AppleDeviceCLI(device: reader.device, cancellation: backend.cancellation) { arguments in
            if arguments.last == "lockState" { return ["passcodeRequired": false] }
            XCTAssertEqual(arguments.last, "displays")
            return display
        }
        let png = try screenPNG().base64EncodedString()
        cli.nativeScreenshot = NativeScreenshotReader(device: reader.device, read: { _ in
            ["displayBefore": display, "display": display, "png": screenshot?().base64EncodedString() ?? png]
        })
        backend.cli = cli
        backend.pasteboard = NativeTextPasteboard(pasteboardIO: clipboard, policy: policy)
        let hid = NativeHIDAdapter(transport: transport, cancellation: backend.cancellation)
        try hid.prepare()
        backend.hid = hid
        return SessionHost(config: config, paths: paths, backend: backend)
    }

    func editorWorker(search: Bool = false, keyboard: String = "", afterFocus: String = "pass") throws
        -> NativeObservationWorker {
        // Keep both editors and the title's identity fixed. Only the staged write changes the title.
        try worker(startup: "responder = '1'", behavior: """
            def node(i, role, label, y):
                attrs = {'5004': role, '2001': label, '2025': True,
                         '2003': dict(x=20, y=y, width=350, height=44)}
                return dict(element=dict(pid=4, objectID=i), attributes=attrs, children=[], childCount=0)
            staged = os.path.exists(__file__ + '.staged')
            children = [node('1', 'UITextField', 'From', 100), node('2', 'UITextField', 'To', 160),
                        node('3', 'UILabel', 'B' if staged else 'A', 40)]
            if \(search ? "True" : "False"):
                children[0]['attributes'].update({'5004':'UISearchBarTextField', '2004':0,
                                                   '2216':dict(location=0, length=0)})
                if os.path.exists(__file__ + '.changed'): responder = '2'
                if os.path.exists(__file__ + '.moved'):
                    children[0]['attributes']['2003']['y'] = 340
                if os.path.exists(__file__ + '.filled'):
                    children[0]['attributes'].update({'2006':'x','2216':dict(location=0,length=1)})
            tree = dict(element=dict(pid=4, objectID='4', application=True), attributes={'3003':'test.app'},
                        children=children, childCount=3)
            now = time.time()
            value = dict(version=1, deviceID=device, rootStable=True, selectionStable=True,
                         startedAt=now, finishedAt=now, tree=tree, supplementalElements=[],
                         display=dict(x=0,y=0,width=390,height=844,displayID=1),
                         collectionStrategy='full_tree_candidate_visibility_keyboard_batch_v1',
                         visibilityCoverage='semantic_candidates', candidateCount=3, keyboardBatchedCandidateCount=0,
                         textResponder=dict(pid=4, objectID=responder))
            \(keyboard)
            if os.path.exists(__file__ + '.partial'):
                for child in children: child['attributes'].pop('2025', None)
                value.update(visibilityCoverage='unavailable', candidateCount=None,
                             reason='candidate_identity_duplicate')
            if command.get('focusPoint'):
                value['focusHit'] = dict(pid=4, objectID='2', **command['focusPoint'])
                responder = '2'
            if command.get('focusFrame'):
                emit({'event':'focusFrame', 'id':command['id']})
                assert json.loads(sys.stdin.readline())['op'] == 'focusReady'
                value['focusCheckUptime'] = time.clock_gettime(time.CLOCK_UPTIME_RAW)
                value['editorConfirmed'] = command.get('confirmEditor', False)
                \(afterFocus)
            emit({'event':'result','id':command['id'],'value':value})
            continue
            """.replacingOccurrences(of: "\n", with: "\n    "))
    }
}

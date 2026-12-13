import XCTest
@testable import IPhoneUseCore

final class NativeEditorClipboardTests: XCTestCase, ObservationWorkerFixture {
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
        let capture = try host.backend.observe()
        let ref = try XCTUnwrap(host.observations.store(capture)["observation"] as? String)
        let request = HostRequest([
            "id": UUID().uuidString, "op": "type-with-method", "version": 1, "session": host.config.session,
            "reference": ref + ":e3", "mode": "insert", "text": "测试", "textMethod": "paste"
        ], config: host.config, reply: { _, _ in XCTFail("Unexpected request rejection") })
        guard request.validate() else { return XCTFail("Expected a valid paste request") }
        let execution = HostRequestExecution(host: host, admission: request)
        execution.run()
        let reply = execution.response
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

    private func makeHost(_ reader: NativeObservationWorker, clipboard: TouchPasteTestIO,
                          transport: KeyboardTransport) throws -> SessionHost {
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
            ["displayBefore": display, "display": display, "png": png]
        })
        backend.cli = cli
        backend.pasteboard = NativeTextPasteboard(pasteboardIO: clipboard)
        let hid = NativeHIDAdapter(transport: transport, cancellation: backend.cancellation)
        try hid.prepare()
        backend.hid = hid
        return SessionHost(config: config, paths: paths, backend: backend)
    }

    private func editorWorker() throws -> NativeObservationWorker {
        // Keep both editors and the title's identity fixed. Only the staged write changes the title.
        try worker(behavior: """
            def node(i, role, label, y):
                attrs = {'5004': role, '2001': label, '2025': True,
                         '2003': dict(x=20, y=y, width=350, height=44)}
                return dict(element=dict(pid=4, objectID=i), attributes=attrs, children=[], childCount=0)
            staged = os.path.exists(__file__ + '.staged')
            children = [node('1', 'UITextField', 'From', 100), node('2', 'UITextField', 'To', 160),
                        node('3', 'UILabel', 'B' if staged else 'A', 40)]
            tree = dict(element=dict(pid=4, objectID='4', application=True), attributes={'3003':'test.app'},
                        children=children, childCount=3)
            now = time.time()
            value = dict(version=1, deviceID=device, rootStable=True, selectionStable=True,
                         startedAt=now, finishedAt=now, tree=tree, supplementalElements=[],
                         display=dict(x=0,y=0,width=390,height=844,displayID=1),
                         collectionStrategy='full_tree_candidate_visibility_keyboard_batch_v1',
                         visibilityCoverage='semantic_candidates', candidateCount=3, keyboardBatchedCandidateCount=0,
                         textResponder=dict(pid=4, objectID='2' if count > 2 else '1'))
            if command.get('focusPoint'):
                value['focusHit'] = dict(pid=4, objectID='2', **command['focusPoint'])
            if command.get('focusFrame'):
                emit({'event':'focusFrame', 'id':command['id']})
                assert json.loads(sys.stdin.readline())['op'] == 'focusReady'
                value['focusCheckUptime'] = time.clock_gettime(time.CLOCK_UPTIME_RAW)
            emit({'event':'result','id':command['id'],'value':value})
            continue
            """.replacingOccurrences(of: "\n", with: "\n    "))
    }
}

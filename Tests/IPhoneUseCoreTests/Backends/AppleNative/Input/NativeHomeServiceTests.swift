import XCTest
import AppleNativeBridge
@testable import IPhoneUseCore

private extension XCTestCase {
    func makeHost(
        reader: AXPReader? = nil, locked: @escaping () -> Bool = { false },
        image: (() -> Data)? = nil, open: @escaping () throws -> NativeTransport
    ) throws -> SessionHost {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try SessionPaths.secureDirectory(root)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let paths = SessionPaths(directory: root.appendingPathComponent("session"))
        try SessionPaths.secureDirectory(paths.directory)
        let config = HostConfiguration(
            session: "s" + String(repeating: "b", count: 32), device: "test", xctestrun: "unused",
            idleTimeoutSeconds: 180, backend: "apple-native")
        let backend = AppleDeviceBackend(
            config: config, paths: paths, axpReader: reader, makeButtonTransport: { _ in try open() })
        let display: [String: Any] = [
            "backlightState": "activeOn",
            "displays": [["primary": true, "displayId": 1, "bounds": [[0, 0], [390, 844]], "pointScale": 1,
                          "currentOrientation": "rot0", "nativeOrientation": "rot0"]]
        ]
        let cli = AppleDeviceCLI(device: config.device, cancellation: backend.cancellation) { args in
            switch args.last {
            case "lockState": return ["passcodeRequired": locked()]
            case "displays": return display
            default: throw IPhoneUseError("fixture", "Unexpected CoreDevice request")
            }
        }
        let png = try screenPNG().base64EncodedString()
        cli.nativeScreenshot = NativeScreenshotReader(device: config.device, read: { _ in
            ["displayBefore": display, "display": display, "png": image?().base64EncodedString() ?? png]
        })
        backend.cli = cli
        let touch = ScriptedTransport()
        touch.onSend = { _ in XCTFail("Home must never fall back to touch") }
        let hid = NativeHIDAdapter(transport: touch, cancellation: backend.cancellation)
        try hid.prepare()
        backend.hid = hid
        return SessionHost(config: config, paths: paths, backend: backend)
    }

    func homeRequest(_ host: SessionHost, changes: [String: Any] = [:]) throws -> HostRequestExecution {
        let backend = try XCTUnwrap(host.backend as? AppleDeviceBackend)
        let frame = try backend.capture()
        let metadata = frame.metadata.merging(changes) { _, value in value }
        let source = CapturedObservation(nodes: frame.nodes, metadata: metadata, screenshot: frame.screenshot)
        let reference = try XCTUnwrap(host.observations.store(source)["observation"] as? String)
        let request = HostRequest([
            "id": UUID().uuidString, "op": "home", "version": 1, "session": host.config.session,
            "reference": reference
        ], config: host.config, reply: { _, _ in XCTFail("Unexpected request rejection") })
        XCTAssertTrue(request.validate())
        return HostRequestExecution(host: host, admission: request)
    }
}

final class NativeHomeServiceTests: XCTestCase, ObservationWorkerFixture {
    func testUnconfirmedAXReleaseRequiresReconnectWithoutAutomaticObservation() throws {
        let worker = try worker(closeBehavior: "if first: sys.exit(1)")
        try worker.prewarm()
        let button = ScriptedTransport()
        let host = try makeHost(reader: AXPReader(persistent: worker)) { button }
        let response = try home(host)
        XCTAssertEqual((response["error"] as? [String: Any])?["code"] as? String, "ax_release_uncertain")
        XCTAssertEqual(response["outcome"] as? String, "not_dispatched")
        XCTAssertEqual(response["requiresObservation"] as? Bool, false)
        XCTAssertNil(response["observation"])
        let cleanup = try XCTUnwrap(response["diagnostics"] as? [String: [String: Bool]])
        XCTAssertEqual(cleanup["axCleanup"]?["connectionClosed"], false)
        try checkRecovery(XCTUnwrap(response["result"] as? [String: Any]), step: "reconnect_and_observe")
        _ = SessionClient.observing(session: host.config.session, action: response) {
            XCTFail("Do not automatically reopen AX on the rejected connection")
            return [:]
        }
        try checkBlockedHome(host)
        let first = try worker.read(cancelled: { false })
        try checkBlockedHome(host)
        let blocked = try home(host)
        XCTAssertEqual(blocked["outcome"] as? String, "not_dispatched")
        XCTAssertEqual((blocked["error"] as? [String: Any])?["code"] as? String, "ax_release_uncertain")
        XCTAssertTrue(button.sends.isEmpty)
        let next = try worker.read(cancelled: { false })
        XCTAssertEqual(try generation(next), try generation(first))
        XCTAssertEqual(next["count"] as? Int, 2)
    }

    private func checkBlockedHome(_ host: SessionHost) throws {
        let status = try host.backend.status()
        let capabilities = try XCTUnwrap(status["capabilities"] as? [String: Bool])
        XCTAssertEqual(capabilities["home"], false)
        XCTAssertEqual(capabilities["tap"], true)
        XCTAssertEqual(capabilities["ax"], true)
        let buttons = try XCTUnwrap(status["systemButtons"] as? [String: Any])
        XCTAssertEqual(buttons["servicePrepared"] as? Bool, true)
        XCTAssertEqual(buttons["errorCode"] as? String, "ax_release_uncertain")
        try checkRecovery(buttons, step: "reconnect_and_observe")
        XCTAssertEqual((status["recovery"] as? [String: Any])?["nextAction"] as? String, "none")
    }

    private func generation(_ result: [String: Any]) throws -> String {
        try XCTUnwrap((result["connectionLease"] as? [String: String])?["generation"])
    }

    private func checkRetiredAX(_ facts: [String: Any], generation: String) throws {
        let released = try XCTUnwrap(facts["axReleaseBeforeHome"] as? [String: Any])
        XCTAssertEqual(released["previousGeneration"] as? String, generation)
        let cleanup = try XCTUnwrap(released["cleanup"] as? [String: Bool])
        XCTAssertEqual(cleanup["connectionClosed"], true)
        XCTAssertEqual(cleanup["tunnelClosed"], true)
        XCTAssertEqual(cleanup["processExited"], true)
    }

    func testFailedPostHomeCapturePreservesDispatchAndAXRelease() throws {
        let worker = try worker()
        let old = try generation(worker.read(cancelled: { false }))
        let button = ScriptedTransport()
        let host = try makeHost(reader: AXPReader(persistent: worker)) { button }
        let request = try homeRequest(host)
        let backend = try XCTUnwrap(host.backend as? AppleDeviceBackend)
        backend.cli?.nativeScreenshot = NativeScreenshotReader(device: host.config.device, read: { _ in
            XCTAssertEqual(button.sends.count, 2, "No screenshot may be requested before Home")
            throw IPhoneUseError("capture_failed", "Simulated post-Home failure")
        })
        request.run()
        XCTAssertEqual(request.response["outcome"] as? String, "unknown")
        XCTAssertEqual(button.sends.count, 2)
        XCTAssertEqual((request.response["observation"] as? [String: Any])?["ok"] as? Bool, false)
        try checkRetiredAX(XCTUnwrap(request.response["result"] as? [String: Any]), generation: old)
    }

    private func home(_ host: SessionHost) throws -> [String: Any] {
        let execution = try homeRequest(host)
        execution.run()
        return execution.response
    }

    func testSetupFailureAndCachedRejectionRequireExplicitRecoveryOnlyForHome() throws {
        for code in ["native_service_socket_unavailable", "native_connect_failed", "native_broker_closed"] {
            var opens = 0
            let host = try makeHost {
                opens += 1
                throw NSError(domain: "iPhone-use.ApplePairing", code: 1, userInfo: [
                    "somaCode": code, NSLocalizedDescriptionKey: "private broker payload"
                ])
            }
            let step = code == "native_broker_closed" ? "reconnect_and_observe" : "resolve_error"
            for expected in ["backend_error", "native_home_unavailable"] {
                let reply = try home(host)
                XCTAssertEqual((reply["error"] as? [String: Any])?["code"] as? String, expected)
                XCTAssertNotNil(host.observations.currentID)
                XCTAssertEqual(reply["outcome"] as? String, "not_dispatched")
                XCTAssertEqual(reply["requiresObservation"] as? Bool, false)
                XCTAssertFalse(String(describing: reply).contains("private broker payload"))
                let result = try XCTUnwrap(reply["result"] as? [String: Any])
                XCTAssertEqual(result["phase"] as? String, "home_service_setup")
                XCTAssertEqual(result["homeServiceErrorCode"] as? String, code)
                XCTAssertEqual(result["inputReportsSent"] as? Int, 0)
                XCTAssertEqual(result["controlAvailable"] as? Bool, true)
                try checkRecovery(result, step: step)
                let status = try host.backend.status()
                XCTAssertFalse(String(describing: status).contains("private broker payload"))
                let buttons = try XCTUnwrap(status["systemButtons"] as? [String: Any])
                XCTAssertEqual(buttons["servicePrepared"] as? Bool, false)
                XCTAssertEqual(buttons["errorCode"] as? String, code)
                try checkRecovery(buttons, step: step)
                let capabilities = try XCTUnwrap(status["capabilities"] as? [String: Bool])
                XCTAssertEqual(capabilities["home"], false)
                XCTAssertEqual(capabilities["tap"], true)
                XCTAssertEqual((status["recovery"] as? [String: Any])?["nextAction"] as? String, "none")
                XCTAssertEqual(opens, 1)
            }
        }
    }

    private func checkRecovery(_ facts: [String: Any], step: String) throws {
        let recovery = try XCTUnwrap(facts["recovery"] as? [String: Any])
        XCTAssertEqual(recovery["nextAction"] as? String, step)
        XCTAssertEqual(recovery["requiresReconnect"] as? Bool, true)
        XCTAssertEqual(recovery["automaticReplayAllowed"] as? Bool, false)
    }

    func testUnknownSetupErrorIsSanitizedAndDoesNotTriggerCaptureOrReplay() throws {
        let host = try makeHost {
            throw NSError(domain: "fixture", code: 1, userInfo: ["somaCode": "private-device-id"])
        }
        let action = try home(host)
        let envelope = SessionClient.observing(session: host.config.session, action: action) {
            XCTFail("A setup rejection must not trigger an extra capture")
            return [:]
        }
        let facts = try XCTUnwrap(action["result"] as? [String: Any])
        XCTAssertEqual(facts["homeServiceErrorCode"] as? String, "native_home_unavailable")
        try checkRecovery(facts, step: "resolve_error")
        XCTAssertFalse(String(describing: envelope).contains("private-device-id"))
        let summary = try XCTUnwrap(AgentOutput.summarize(envelope)["agentSummary"] as? [String: Any])
        XCTAssertEqual(summary["automaticReplayAllowed"] as? Bool, false)
        XCTAssertTrue((summary["recoveryHint"] as? String)?.contains("reconnect and observe") == true)
    }

    func testClosingSessionTakesPriorityOverServiceRecovery() throws {
        var cancellation: NativeCancellation?
        let host = try makeHost {
            cancellation?.cancel()
            throw NSError(domain: "fixture", code: 1, userInfo: ["somaCode": "native_service_unavailable"])
        }
        cancellation = try XCTUnwrap(host.backend as? AppleDeviceBackend).cancellation
        let response = try home(host)
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        XCTAssertEqual(response["outcome"] as? String, "not_dispatched")
        XCTAssertEqual(result["inputReportsSent"] as? Int, 0)
        XCTAssertEqual(result["controlErrorCode"] as? String, "native_session_closing")
        try checkRecovery(result, step: "reconnect_and_observe")
    }

    func testSuccessfulSetupLeavesHomeAvailableWithoutClaimingDeviceConfirmation() throws {
        let button = ScriptedTransport()
        let host = try makeHost { button }
        let response = try home(host)
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        XCTAssertEqual(response["outcome"] as? String, "unknown")
        XCTAssertEqual(result["transportStatus"] as? String, "sent")
        XCTAssertNil(result["homeServiceErrorCode"])
        XCTAssertEqual(button.sends.count, 2)
        let status = try host.backend.status()
        XCTAssertEqual((status["capabilities"] as? [String: Bool])?["home"], true)
        XCTAssertEqual((status["systemButtons"] as? [String: Any])?["servicePrepared"] as? Bool, true)
    }

    func testUncertainSendPreservesExecutionFactsAndNeverReopensService() throws {
        let worker = try worker()
        let old = try generation(worker.read(cancelled: { false }))
        var opens = 0
        let button = ScriptedTransport()
        button.onSend = { _ in throw IPhoneUseError("native_connection_lost", "Lost send completion") }
        let host = try makeHost(reader: AXPReader(persistent: worker)) {
            opens += 1
            return button
        }
        let response = try home(host)
        XCTAssertEqual(response["outcome"] as? String, "unknown")
        XCTAssertEqual(response["requiresObservation"] as? Bool, true)
        XCTAssertEqual((response["error"] as? [String: Any])?["code"] as? String, "native_input_uncertain")
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        XCTAssertNil(result["homeServiceErrorCode"])
        XCTAssertEqual(result["transportStatus"] as? String, "uncertain")
        try checkRetiredAX(result, generation: old)
        try checkRecovery(result, step: "reconnect_and_observe")
        XCTAssertEqual(opens, 1)
        XCTAssertEqual(button.sends.map { (($0["payload"] as? [String: Any])?["state"] as? ASNativeUnsigned)?.value },
                       [1, 2]) // One down and a best-effort release on the same service.
    }
}

extension NativeHomeServiceTests {
    func testHomeIgnoresObservationAgeAndUnavailablePreview() throws {
        let button = ScriptedTransport()
        let host = try makeHost { button }
        for changes: [String: Any] in [
            ["captureStartedUptime": ProcessInfo.processInfo.systemUptime - 60],
            ["captureSource": "preview_decoded_frame", "previewGeneration": "unavailable",
             "previewGuardLease": "retired", "screenContext": ["invalid": true]]
        ] {
            let before = button.sends.count
            let request = try homeRequest(host, changes: changes)
            request.run()
            let facts = try XCTUnwrap(request.response["result"] as? [String: Any])
            XCTAssertEqual(button.sends.count, before + 2)
            XCTAssertEqual(request.response["outcome"] as? String, "unknown")
            XCTAssertEqual(facts["transportStatus"] as? String, "sent")
            XCTAssertEqual(facts["buttonReleaseQueued"] as? Bool, true)
            XCTAssertEqual(facts["preInputCaptures"] as? Int, 0)
            XCTAssertNil(facts["screenGuard"])
            XCTAssertNil(facts["homeBaselineID"])
            XCTAssertNotNil(facts["afterObservationID"])
            XCTAssertNotEqual(facts["sourceObservationID"] as? String, facts["afterObservationID"] as? String)
        }
    }

    func testChangedScreenDoesNotRequireAnExtraCaptureBeforeHome() throws {
        let button = ScriptedTransport()
        let white = try screenPNG()
        let black = try screenPNG(patches: [(CGRect(x: 0, y: 0, width: 390, height: 844), [0, 0, 0])])
        var changed = false
        let host = try makeHost(image: {
            if changed { XCTAssertEqual(button.sends.count, 2) }
            return changed ? black : white
        }, open: { button })
        let request = try homeRequest(host)
        changed = true
        request.run()
        XCTAssertEqual(button.sends.count, 2)
        XCTAssertEqual((request.response["observation"] as? [String: Any])?["ok"] as? Bool, true)
    }

    func testHomeStillRequiresDeviceSessionAndDisplayOwnership() throws {
        let button = ScriptedTransport()
        let host = try makeHost { button }
        for changes: [String: Any] in [
            ["deviceID": "other"], ["sessionGeneration": "old"], ["displayID": UInt64(2)]
        ] {
            let request = try homeRequest(host, changes: changes)
            request.run()
            XCTAssertEqual(request.response["outcome"] as? String, "not_dispatched")
            XCTAssertTrue(button.sends.isEmpty)
        }
    }

    func testLockDuringAXReleaseBlocksHomeAndRetainsCleanupReceipt() throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: marker) }
        let worker = try worker(closeBehavior: "open(\(String(reflecting: marker.path)), 'w').close()")
        let old = try generation(worker.read(cancelled: { false }))
        let button = ScriptedTransport()
        let host = try makeHost(reader: AXPReader(persistent: worker), locked: {
            FileManager.default.fileExists(atPath: marker.path)
        }, open: { button })
        let rejected = try home(host)
        try checkRetiredAX(XCTUnwrap(rejected["result"] as? [String: Any]), generation: old)
        XCTAssertEqual((rejected["error"] as? [String: Any])?["code"] as? String, "device_locked")
        try checkNeedsObservation(host, rejected)
        XCTAssertTrue(button.sends.isEmpty)
    }

    func testHomeInvalidatesReferenceOnMissingDisplayFromEitherSource() throws {
        for persistent in [false, true] {
            let button = ScriptedTransport()
            let host = try makeHost { button }
            let request = try homeRequest(host)
            let backend = try XCTUnwrap(host.backend as? AppleDeviceBackend)
            if persistent {
                let screen = try worker(kind: "screenshot", behavior: """
                    assert command['op'] == 'inputState'
                        emit({'event':'result','id':command['id'],'value':{'deviceID':device,'display':{},
                            'passcodeRequired':False,'lockdownGeneration':generation,'lockReadSequence':1}})
                        continue
                    """)
                try screen.prewarm()
                backend.cli?.nativeScreenshot = NativeScreenshotReader(worker: screen)
            } else {
                backend.cli = AppleDeviceCLI(device: host.config.device, cancellation: backend.cancellation) {
                    $0.last == "lockState" ? ["passcodeRequired": false] : [:]
                }
            }
            request.run()
            let error = try XCTUnwrap(request.response["error"] as? [String: Any])
            XCTAssertEqual(error["code"] as? String, "native_display_unavailable")
            try checkNeedsObservation(host, request.response)
            XCTAssertTrue(button.sends.isEmpty)
        }
    }

    private func checkNeedsObservation(_ host: SessionHost, _ action: [String: Any]) throws {
        XCTAssertEqual(action["outcome"] as? String, "not_dispatched")
        XCTAssertEqual(action["requiresObservation"] as? Bool, true)
        XCTAssertNil(host.observations.currentID)
        let facts = try XCTUnwrap(action["result"] as? [String: Any])
        let recovery = try XCTUnwrap(facts["recovery"] as? [String: Any])
        XCTAssertEqual(recovery["nextAction"] as? String, "observe")
        XCTAssertEqual(recovery["automaticReplayAllowed"] as? Bool, false)
        var captures = 0
        _ = SessionClient.observing(session: host.config.session, action: action) {
            captures += 1
            return ["ok": true]
        }
        XCTAssertEqual(captures, 1)
    }
}

extension NativePreviewTests {
    func testHomeBaselineFailureOnlyChangesObservationSource() throws {
        let client = try PreviewCaptureClient(device: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: client.directory) }
        let warmup = TapPreviewWarmup(media: client, prewarm: false)
        defer { try? warmup.release(reason: "stopped") }
        try withStandalonePreview(warmup: warmup) { preview, _, _, _, _ in
            let button = ScriptedTransport()
            let host = try makeHost { button }
            let backend = try XCTUnwrap(host.backend as? AppleDeviceBackend)
            backend.tapWarmup = warmup
            let request = try homeRequest(host, changes: [
                "captureSource": "preview_decoded_frame", "previewGeneration": preview.generation,
                "previewGuardLease": "retired" // No geometry for this binding.
            ])
            request.run()
            let facts = try XCTUnwrap(request.response["result"] as? [String: Any])
            XCTAssertEqual(button.sends.count, 2)
            XCTAssertEqual(facts["transportStatus"] as? String, "sent")
            XCTAssertNil(facts["homeBaselineID"])
            XCTAssertEqual(facts["previewFrameFailureReason"] as? String, "binding_changed")
            let frame = try XCTUnwrap(host.observations.entries.last?.capture)
            XCTAssertEqual(frame.metadata["captureSource"] as? String, "instruments_screenshot")
            XCTAssertEqual(frame.stabilityReceipt?["previewFallback"] as? Bool, true)
            XCTAssertEqual((frame.metadata["previewTap"] as? [String: Any])?["reason"] as? String, "binding_changed")
        }
    }
}

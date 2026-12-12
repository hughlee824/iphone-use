import XCTest
import AppleNativeBridge
@testable import IPhoneUseCore

final class NativeHomeServiceTests: XCTestCase, ObservationWorkerFixture {
    private func makeHost(
        reader: AXPReader? = nil, open: @escaping () throws -> NativeTransport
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
        let cli = AppleDeviceCLI(device: config.device, cancellation: backend.cancellation) { _ in
            throw IPhoneUseError("fixture", "Unexpected CoreDevice request")
        }
        let display: [String: Any] = [
            "backlightState": "activeOn",
            "displays": [["primary": true, "displayId": 1, "bounds": [[0, 0], [390, 844]], "pointScale": 1,
                          "currentOrientation": "rot0", "nativeOrientation": "rot0"]]
        ]
        let png = try screenPNG().base64EncodedString()
        cli.nativeScreenshot = NativeScreenshotReader(device: config.device, read: { _ in
            ["displayBefore": display, "display": display, "png": png]
        })
        backend.cli = cli
        let touch = ScriptedTransport()
        touch.onSend = { _ in XCTFail("Home must never fall back to touch") }
        let hid = NativeHIDAdapter(transport: touch, cancellation: backend.cancellation)
        try hid.prepare()
        backend.hid = hid
        return SessionHost(config: config, paths: paths, backend: backend)
    }

    private func homeRequest(_ host: SessionHost) throws -> HostRequestExecution {
        let backend = try XCTUnwrap(host.backend as? AppleDeviceBackend)
        let reference = try XCTUnwrap(host.observations.store(backend.capture())["observation"] as? String)
        let request = HostRequest([
            "id": UUID().uuidString, "op": "home", "version": 1, "session": host.config.session,
            "reference": reference
        ], config: host.config, reply: { _, _ in XCTFail("Unexpected request rejection") })
        XCTAssertTrue(request.validate())
        return HostRequestExecution(host: host, admission: request)
    }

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

    func testRejectedGuardRetainsSuccessfulAXRelease() throws {
        let worker = try worker()
        let old = try generation(worker.read(cancelled: { false }))
        let button = ScriptedTransport()
        let host = try makeHost(reader: AXPReader(persistent: worker)) { button }
        let request = try homeRequest(host)
        let backend = try XCTUnwrap(host.backend as? AppleDeviceBackend)
        backend.cli?.nativeScreenshot = NativeScreenshotReader(device: host.config.device, read: { _ in
            throw IPhoneUseError("capture_failed", "Simulated guard failure")
        })
        request.run()
        XCTAssertEqual(request.response["outcome"] as? String, "not_dispatched")
        XCTAssertTrue(button.sends.isEmpty)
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

import XCTest
@testable import IPhoneUseCore

final class RunnerLifecycleTests: XCTestCase {
    func testHomeConfirmsInputWithoutClaimingStaticDestination() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let response: [String: Any] = [
            "ok": true,
            "execution": ["started": true, "inputCompleted": true, "completed": true],
            "result": ["kind": "home", "homeNavigationCompleted": true, "homeScreenConfirmed": false]
        ]
        let result = try ActionReply.decode(
            XCTestCapture.actionResponse(response, directory: directory, expectedHome: true))
        XCTAssertEqual(result["homeScreenConfirmed"] as? Bool, false)
        // Missing observation is separate from acknowledged execution.
        XCTAssertNoThrow(try XCTestCapture.actionResponse(response, directory: directory))
        var invalid = response; invalid["result"] = ["kind": "home"]
        XCTAssertThrowsError(
            try XCTestCapture.actionResponse(invalid, directory: directory, expectedHome: true))
    }

    private func reply(relaunch: Bool, stopped: Bool) -> [String: Any] {
        [
            "ok": true, "execution": ["started": relaunch || !stopped, "completed": true],
            "result": [
                "bundleId": "com.example.probe", "operation": relaunch ? "relaunch" : "terminate",
                "alreadyStopped": stopped, "terminationRequested": !stopped,
                "terminationAcknowledged": !stopped,
                "stoppedConfirmed": true, "launchRequested": relaunch, "launchAcknowledged": relaunch,
                "foregroundConfirmed": relaunch, "appState": relaunch ? 4 : 1
            ]
        ]
    }

    func testConfirmedTransitionsAndAlreadyStoppedNoOp() throws {
        for relaunch in [false, true] {
            for stopped in [false, true] {
                let result = try XCTestBackend.lifecycleResponse(
                    reply(relaunch: relaunch, stopped: stopped), bundle: "com.example.probe",
                    relaunch: relaunch)
                XCTAssertEqual(
                    (result["execution"] as? [String: Any])?["started"] as? Bool, relaunch || !stopped)
                XCTAssertEqual(result["stoppedConfirmed"] as? Bool, true)
            }
        }
    }

    func testIncompleteOrWrongTargetFactsRemainUnknown() throws {
        for key in [
            "bundleId", "operation", "alreadyStopped", "stoppedConfirmed", "terminationAcknowledged",
            "launchAcknowledged", "foregroundConfirmed", "appState"
        ] {
            var response = reply(relaunch: true, stopped: false)
            var result = (try XCTUnwrap(response["result"] as? [String: Any]))
            result.removeValue(forKey: key)
            response["result"] = result
            XCTAssertThrowsError(
                try XCTestBackend.lifecycleResponse(response, bundle: "com.example.probe", relaunch: true)
            ) {
                XCTAssertEqual(($0 as? ActionFailure)?.possiblyExecuted, true)
            }
        }
        XCTAssertThrowsError(
            try XCTestBackend.lifecycleResponse(
                reply(relaunch: false, stopped: true), bundle: "com.example.other", relaunch: false))
    }

    func testFailureAfterTerminationPreservesPartialFacts() {
        let response: [String: Any] = [
            "ok": false, "execution": ["started": true, "completed": false],
            "errorCode": "app_stop_unconfirmed",
            "result": ["terminationRequested": true, "launchRequested": false]
        ]
        XCTAssertThrowsError(
            try XCTestBackend.lifecycleResponse(response, bundle: "com.example.probe", relaunch: true)
        ) {
            let failure = $0 as? ActionFailure
            XCTAssertEqual(failure?.possiblyExecuted, true)
            XCTAssertEqual(failure?.result?["launchRequested"] as? Bool, false)
            XCTAssertEqual((failure?.result?["execution"] as? [String: Any])?["started"] as? Bool, true)
        }
    }

    func testConnectAndStatusReportOnlyExplicitDeviceHomeSupport() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = HostConfiguration(
            session: "s" + String(repeating: "a", count: 32), device: "fixture", xctestrun: "fixture",
            idleTimeoutSeconds: 180)
        let backend = XCTestBackend(config: config, paths: SessionPaths(directory: directory))
        var capabilities: [String: Any] = [
            "lifecycleOwner": "host", "observationVersion": 4, "actionVersion": 13,
            "launchVersion": 2, "frameStabilityVersion": 2, "screenGuardVersion": 1,
            "previewGeometryVersion": 2, "inputProgressVersion": 1, "displaySelectionVersion": 1
        ]
        let cases: [(Any?, Bool)] = [(true, true), (nil, false), (false, false), (NSNumber(value: 1), false)]
        for (flag, expected) in cases {
            capabilities["deviceHome"] = flag
            try backend.applyRunnerCapabilities(capabilities)
            for connecting in [true, false] {
                let status = backend.statusSnapshot(sequence: 1, connecting: connecting)
                XCTAssertEqual(status["deviceHomeSupported"] as? Bool, expected)
            }
        }
    }

    func testHomeBindsDeviceDisplayAndConsumesScreenshotOnlyObservation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ObservationCache(directory: directory)
        _ = try cache.store(
            CapturedObservation(
                nodes: [], metadata: ["displayID": UInt64(8), "scope": "unknown", "axStatus": "unavailable"],
                screenshot: screenPNG()))
        let action = try DeviceAction(operation: "home", request: ["reference": "o1"])
        let target = try cache.resolveTarget(for: action)
        XCTAssertNil(target.textGuard)
        XCTAssertThrowsError(try XCTestBackend.actionFields(action, target: target)) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "runner_needs_rebuild")
        }
        let fields = try XCTestBackend.actionFields(action, target: target, supportsDeviceHome: true)
        XCTAssertNil(fields["screenGuard"])
        XCTAssertEqual(fields["kind"] as? String, "home")
        let expected = try XCTUnwrap(fields["target"] as? [String: Any])
        XCTAssertEqual(expected["scope"] as? String, "device")
        XCTAssertEqual(expected["displayID"] as? UInt64, 8)
        XCTAssertEqual(Set(expected.keys), ["scope", "displayID"])
        let previous = cache.beginAction(); cache.finishAction(previous: previous, dispatched: true)
        XCTAssertThrowsError(try cache.resolveTarget(for: action))
    }

    func testHomeRejectsMissingDisplayBinding() throws {
        let action = try DeviceAction(operation: "home", request: ["reference": "o1"])
        let target = ObservedTarget(context: [:], path: [])
        XCTAssertThrowsError(try XCTestBackend.actionFields(action, target: target, supportsDeviceHome: true)) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "screen_context_changed")
        }
    }
}

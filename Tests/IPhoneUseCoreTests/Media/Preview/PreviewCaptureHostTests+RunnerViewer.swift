import XCTest
@testable import IPhoneUseCore

extension PreviewCaptureHostTests {
    private func runnerWithPreview(_ client: PreviewCaptureClient, browser: Bool = false) -> XCTestBackend {
        let config = HostConfiguration(
            session: "s" + String(repeating: "c", count: 32), device: client.device, xctestrun: "fixture",
            idleTimeoutSeconds: 180, backend: "xctest", startupPreviewPort: browser ? 8765 : nil,
            prewarmPreview: true, showPreviewViewer: false, managedPreview: !browser)
        let backend = XCTestBackend(config: config, paths: SessionPaths(directory: client.directory))
        backend.recording = client
        return backend
    }

    func testManagedRunnerDoesNotBlockAuthorizationAndJoinsLateWarmOnCancel() throws {
        let generation = UUID().uuidString
        let entered = expectation(description: "Warm requested once")
        let released = expectation(description: "Late ownership released")
        let gate = DispatchSemaphore(value: 0)
        let client = try fixtureClient { request in
            var result: [String: Any] = [:]
            switch request["op"] as? String {
            case "ping": result = ["captureGeneration": generation, "runtimeID": UpgradeRuntime.identity]
            case "preview-warm":
                entered.fulfill()
                XCTAssertEqual(gate.wait(timeout: .now() + 4), .success)
                result = ["ownsWarmPreview": true, "generation": "\(UUID()):0"]
            case "release-warm":
                XCTAssertEqual(request["captureGeneration"] as? String, generation)
                result = ["prewarmCleanupAcknowledged": true, "warmPreviewReleased": true]
                released.fulfill()
            default: XCTFail("Unexpected media call")
            }
            return ["ok": true, "captureGeneration": generation, "result": result]
        }
        let backend = runnerWithPreview(client)
        try backend.startConfiguredPreview()
        try backend.startConfiguredPreview()
        wait(for: [entered], timeout: 3)
        backend.cancelCurrent()
        gate.signal()
        let warm = try XCTUnwrap(backend.stop()["warmPreview"] as? [String: Any])
        wait(for: [released], timeout: 3)
        XCTAssertEqual(warm["state"] as? String, "released")
        XCTAssertEqual(warm["viewerCleanupAcknowledged"] as? Bool, true)
        XCTAssertEqual(backend.sessionPreview?.viewer.status["state"], "unavailable")
    }

    func testSetupBrowserPublishesURLButPreservesIndependentStream() throws {
        let generation = UUID().uuidString
        let stream = UUID().uuidString
        let url = "http://127.0.0.1:8765/v/\(UUID())/"
        let client = try fixtureClient { request in
            var result: [String: Any] = [:]
            switch request["op"] as? String {
            case "ping": result = ["captureGeneration": generation, "runtimeID": UpgradeRuntime.identity]
            case "preview-warm":
                XCTAssertEqual(request["port"] as? Int, 8765)
                XCTAssertEqual(request["portExplicit"] as? Bool, true)
                result = ["ownsWarmPreview": false, "generation": "\(stream):0", "url": url]
            case "status":
                XCTAssertEqual(request["captureGeneration"] as? String, generation)
                result = ["preview": ["generation": "\(stream):1"]]
            default: XCTFail("Must not release borrowed media")
            }
            return ["ok": true, "captureGeneration": generation, "result": result]
        }
        let backend = runnerWithPreview(client, browser: true)
        try backend.startConfiguredPreview()
        let path = client.directory.appendingPathComponent("connection-progress.json")
        XCTAssertEqual(try jsonObject(Data(contentsOf: path))["previewURL"] as? String, url)
        let warm = try XCTUnwrap(backend.stop()["warmPreview"] as? [String: Any])
        XCTAssertEqual(warm["state"] as? String, "preserved")
        XCTAssertEqual(warm["prewarmCleanupAcknowledged"] as? Bool, true)
    }

    func testSetupPortRejectionCannotPublishOrClaimAnotherPreview() throws {
        let generation = UUID().uuidString
        let url = "http://127.0.0.1:9876/v/\(UUID())/"
        let cleanup = expectation(description: "Confirm no late acquisition")
        let client = try fixtureClient { request in
            switch request["op"] as? String {
            case "ping":
                return ["ok": true, "result": ["captureGeneration": generation, "runtimeID": UpgradeRuntime.identity]]
            case "preview-warm":
                return ["ok": false, "captureGeneration": generation,
                        "error": ["code": "preview_already_running", "message": "Existing source at \(url)"]]
            case "release-warm":
                cleanup.fulfill()
                return ["ok": true, "captureGeneration": generation,
                        "result": ["prewarmCleanupAcknowledged": true, "warmPreviewReleased": false]]
            default: XCTFail("Unexpected media operation"); return ["ok": false]
            }
        }
        let backend = runnerWithPreview(client, browser: true)
        try backend.startConfiguredPreview()
        let path = client.directory.appendingPathComponent("connection-progress.json")
        let progress = try jsonObject(Data(contentsOf: path))
        XCTAssertTrue(progress["previewURL"] is NSNull)
        XCTAssertFalse(try XCTUnwrap(progress["previewError"] as? String).contains(url))
        let warm = try XCTUnwrap(backend.stop()["warmPreview"] as? [String: Any])
        XCTAssertEqual(warm["state"] as? String, "unavailable")
        wait(for: [cleanup], timeout: 2)
    }

    func testManagedRunnerProgressRetainsAuthorizationWithoutBrowserCapability() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let auth = RunnerAuthorization(directory: folder, viewerManaged: true)
        auth.receive(["kind": "monitor_ready"])
        auth.bind(runnerPID: 41)
        auth.receive(["kind": "client", "runner": 41, "manager": 99])
        auth.receive(["kind": "required", "manager": 99])
        auth.setPreviewError("Preview unavailable")
        let facts = auth.snapshot()
        XCTAssertEqual(facts["viewerManaged"] as? Bool, true)
        XCTAssertEqual(facts["requiresUserAction"] as? Bool, true)
        XCTAssertEqual(facts["reason"] as? String, "ui_automation_authorization_required")
        XCTAssertTrue(facts["previewURL"] is NSNull)
    }
}

import XCTest
@testable import IPhoneUseCore

extension PreviewCaptureHostTests {
    func testRunnerHandshakeSkipsBlockedCaptureForVisibleAndHiddenViewers() throws {
        for show in [true, false] {
            let generation = UUID().uuidString
            let stream = "\(UUID()):0"
            let entered = expectation(description: "Warm request waiting for media")
            let gate = DispatchSemaphore(value: 0)
            let client = try fixtureClient { request in
                let result: [String: Any]
                switch request["op"] as? String {
                case "ping":
                    result = ["captureGeneration": generation, "runtimeID": UpgradeRuntime.identity]
                case "preview-warm":
                    entered.fulfill()
                    XCTAssertEqual(gate.wait(timeout: .now() + 5), .success)
                    result = ["ownsWarmPreview": false, "generation": stream]
                case "status":
                    result = ["runtimeID": UpgradeRuntime.identity,
                              "preview": ["state": "streaming", "generation": stream],
                              "recording": ["state": "idle", "mediaConnectionOpen": true]]
                default: XCTFail("Unexpected capture request"); return ["ok": false]
                }
                return ["ok": true, "captureGeneration": generation, "result": result]
            }
            let config = HostConfiguration(
                session: "s" + String(repeating: "a", count: 32), device: client.device, xctestrun: "fixture",
                idleTimeoutSeconds: 180, backend: "xctest", prewarmPreview: true, showPreviewViewer: show)
            let backend = XCTestBackend(config: config, paths: SessionPaths(directory: client.directory))
            backend.recording = client
            try backend.startConfiguredPreview()
            wait(for: [entered], timeout: 3)
            let initial = backend.statusSnapshot(sequence: 42, connecting: true)
            XCTAssertEqual(initial["sequence"] as? Int, 42)
            XCTAssertEqual((initial["preview"] as? [String: String])?["state"], "pending")
            XCTAssertEqual((initial["viewer"] as? [String: String])?["state"], show ? "pending" : "closed")
            XCTAssertEqual((initial["recording"] as? [String: String])?["state"], "idle")
            XCTAssertEqual((initial["connection"] as? [String: Any])?["viewerManaged"] as? Bool, true)
            gate.signal()
            let status = backend.statusSnapshot(sequence: 43, connecting: false)
            XCTAssertEqual((status["preview"] as? [String: Any])?["generation"] as? String, stream)
            XCTAssertEqual((status["recording"] as? [String: Any])?["mediaConnectionOpen"] as? Bool, true)
            _ = backend.stop()
        }
    }
}

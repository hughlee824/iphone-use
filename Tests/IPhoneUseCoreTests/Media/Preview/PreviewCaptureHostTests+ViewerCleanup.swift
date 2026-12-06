import XCTest
@testable import IPhoneUseCore

extension PreviewCaptureHostTests {
    private final class StuckViewer: ViewerProcess {
        let running = true
        func close() -> Bool { false }
    }

    func testStuckWindowNeverMasksWarmReleaseOrSuccessfulStop() throws {
        let generation = UUID().uuidString
        let release = expectation(description: "Owned warm stream released")
        let stop = expectation(description: "Explicit preview stop reached capture")
        let client = try fixtureClient { request in
            var result: [String: Any] = [:]
            switch request["op"] as? String {
            case "ping": result = ["captureGeneration": generation, "runtimeID": UpgradeRuntime.identity]
            case "preview-warm":
                result = ["ownsWarmPreview": true, "generation": "\(UUID()):1", "viewerLease": UUID().uuidString]
            case "status": break
            case "release-warm":
                XCTAssertEqual(request["captureGeneration"] as? String, generation)
                result = ["prewarmCleanupAcknowledged": true]
                release.fulfill()
            case "preview-stop":
                result = ["state": "stopped"]
                stop.fulfill()
            default: XCTFail("Unexpected capture operation")
            }
            return ["ok": true, "captureGeneration": generation, "result": result]
        }
        let backend = AppleDeviceBackend(
            config: HostConfiguration(session: "s" + String(repeating: "b", count: 32),
                                      device: client.device, xctestrun: "fixture", idleTimeoutSeconds: 180),
            paths: SessionPaths(directory: client.directory), axpReader: nil)
        backend.independentMedia = client
        let launched = expectation(description: "Window launched")
        let warmup = TapPreviewWarmup(media: client, showViewer: true) { _ in
            launched.fulfill()
            return StuckViewer()
        }
        backend.tapWarmup = warmup
        warmup.start()
        wait(for: [launched], timeout: 3)
        XCTAssertThrowsError(try backend.stopPreview()) {
            let failure = $0 as? ActionFailure
            XCTAssertEqual(failure?.code, "viewer_cleanup_pending")
            XCTAssertEqual(failure?.result?["viewerCleanupAcknowledged"] as? Bool, false)
            XCTAssertEqual((failure?.result?["preview"] as? [String: String])?["state"], "stopped")
        }
        wait(for: [release, stop], timeout: 3, enforceOrder: true)
        let receipt = backend.stop()
        XCTAssertEqual(receipt["viewerCleanupAcknowledged"] as? Bool, false)
        XCTAssertEqual(receipt["shutdownAcknowledged"] as? Bool, false)
        XCTAssertEqual(receipt["connectionsClosed"] as? Bool, false)
        XCTAssertEqual(receipt["recordingCleanupAcknowledged"] as? Bool, true)
        XCTAssertNil(receipt["prewarmCleanupError"])
    }
}

import Foundation
import XCTest
@testable import IPhoneUseCore

extension NativeObservationWorkerTests {
    private func preparationBackend() -> AppleDeviceBackend {
        let config = HostConfiguration(session: "s" + String(repeating: "c", count: 32),
                                       device: "test", xctestrun: "fixture", idleTimeoutSeconds: 180)
        let paths = SessionPaths(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString))
        return AppleDeviceBackend(config: config, paths: paths, axpReader: nil)
    }

    private func waitForScreenshotLaunch(_ script: String) {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while !FileManager.default.fileExists(atPath: script + ".starts") {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                return XCTFail("Screenshot worker did not start during AX preparation")
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
    }

    func testScreenshotPrewarmOverlapsAXAndSurvivesAXFailure() throws {
        // Neither side can finish before the other starts. No latency comparison is needed.
        let screen = try worker(kind: "screenshot", startup: """
        deadline = time.monotonic() + 5
        while not os.path.exists(__file__ + '.release'):
            if time.monotonic() >= deadline: sys.exit(1)
            time.sleep(0.005)
        """)
        let script = try XCTUnwrap(screen.arguments.last)
        let backend = preparationBackend()
        let ready = backend.prewarmScreenshot(screen) {
            self.waitForScreenshotLaunch(script)
            XCTAssertTrue(FileManager.default.createFile(atPath: script + ".release", contents: nil))
            throw IPhoneUseError("axp_unavailable", "Optional AX worker unavailable")
        }
        XCTAssertTrue(ready)
        XCTAssertNotNil(screen.inputStateGeneration)
        XCTAssertNil(backend.failedScreenshotPrewarm)
        XCTAssertEqual(screen.close()["connectionClosed"] as? Bool, true)
    }

    func testFailedScreenshotPrewarmDoesNotCancelAXPreparation() throws {
        let screen = try worker(kind: "screenshot", startup: """
        emit({'event':'closed','error':'unavailable','cleanup':{'connectionClosed':True,'tunnelClosed':True}})
        sys.exit(1)
        """)
        let reader = try worker(kind: "ax")
        let backend = preparationBackend()
        var prepared = false
        let ready = backend.prewarmScreenshot(screen) {
            try reader.prewarm(cancelled: { backend.cancellation.isCancelled })
            prepared = true
        }
        XCTAssertFalse(ready)
        XCTAssertTrue(prepared)
        XCTAssertEqual(try reader.read(cancelled: { false })["count"] as? Int, 1)
        XCTAssertEqual(backend.failedScreenshotPrewarm?["processExited"] as? Bool, true)
        XCTAssertEqual(backend.stop()["shutdownAcknowledged"] as? Bool, true)
    }

    func testCancellationWhileBothWorkersPrepareJoinsScreenshotAndRetainsCleanup() throws {
        let screen = try worker(kind: "screenshot", startup: """
        assert json.loads(sys.stdin.readline())['op'] == 'close'
        emit({'event':'closed','cleanup':{'connectionClosed':True,'tunnelClosed':False}})
        sys.exit(1)
        """)
        let script = try XCTUnwrap(screen.arguments.last)
        let backend = preparationBackend()
        let ready = backend.prewarmScreenshot(screen) {
            self.waitForScreenshotLaunch(script)
            backend.cancelCurrent()
        }
        XCTAssertFalse(ready)
        let cleanup = try XCTUnwrap(backend.failedScreenshotPrewarm)
        XCTAssertEqual(cleanup["processExited"] as? Bool, true)
        XCTAssertEqual(cleanup["connectionClosed"] as? Bool, true)
        XCTAssertEqual(cleanup["tunnelClosed"] as? Bool, false)
        XCTAssertEqual(backend.stop()["shutdownAcknowledged"] as? Bool, false)
    }

    func testCancellationAfterScreenshotReadyClosesItBeforePublication() throws {
        let screen = try worker(kind: "screenshot")
        let script = try XCTUnwrap(screen.arguments.last)
        let backend = preparationBackend()
        let ready = backend.prewarmScreenshot(screen) {
            self.waitForScreenshotLaunch(script)
            // The worker lock is held until the ready message is consumed.
            XCTAssertNotNil(screen.inputStateGeneration)
            backend.cancelCurrent()
        }
        XCTAssertFalse(ready)
        XCTAssertNil(screen.inputStateGeneration)
        XCTAssertEqual(backend.failedScreenshotPrewarm?["processExited"] as? Bool, true)
        XCTAssertEqual(backend.stop()["shutdownAcknowledged"] as? Bool, true)
    }
}

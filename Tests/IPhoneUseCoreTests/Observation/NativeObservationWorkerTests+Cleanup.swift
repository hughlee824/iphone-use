import Foundation
import XCTest
@testable import IPhoneUseCore

extension NativeObservationWorkerTests {
    func testSuccessfulReplacementCannotEraseUnconfirmedUSBStop() throws {
        let failure = "if first: emit({'event':'closed','error':'read failed','cleanup':"
            + "{'connectionClosed':False,'tunnelClosed':True,'lockdownClosed':False,"
            + "'lockdownSessionStarted':True,'lockdownSessionStopped':False,'lockdownDisconnected':True}}); break"
        let screen = try worker(kind: "screenshot", behavior: failure)
        try screen.prewarm()
        let first = try XCTUnwrap(screen.inputStateGeneration)
        XCTAssertThrowsError(try screen.readInputState(generation: first, cancelled: { false }))
        XCTAssertEqual(try screen.read(cancelled: { false })["count"] as? Int, 1)
        XCTAssertNotEqual(screen.inputStateGeneration, first)
        let cleanup = screen.close()
        XCTAssertEqual(cleanup["processExited"] as? Bool, true)
        XCTAssertEqual(cleanup["tunnelClosed"] as? Bool, true)
        XCTAssertEqual(cleanup["lockdownDisconnected"] as? Bool, true)
        XCTAssertEqual(cleanup["lockdownSessionStopped"] as? Bool, false)
        XCTAssertEqual(cleanup["lockdownClosed"] as? Bool, false)
        XCTAssertEqual(cleanup["connectionClosed"] as? Bool, false)
        XCTAssertEqual(screen.close()["connectionClosed"] as? Bool, false)
    }

    func testLostUSBWorkerReceiptSurvivesCaptureRetry() throws {
        let screen = try worker(kind: "screenshot", behavior: "if first: sys.exit(1)")
        XCTAssertEqual(try screen.read(cancelled: { false })["count"] as? Int, 1)
        let cleanup = screen.close()
        XCTAssertEqual(cleanup["processExited"] as? Bool, true)
        XCTAssertEqual(cleanup["lockdownClosed"] as? Bool, false)
        XCTAssertEqual(cleanup["connectionClosed"] as? Bool, false)
        XCTAssertEqual(cleanup["tunnelClosed"] as? Bool, false)
    }

    func testReplacementAfterConfirmedReleaseCanStillAcknowledgeCleanup() throws {
        let failure = "if first: emit({'event':'closed','error':'read failed','errorKind':'connection',"
            + "'cleanup':{'connectionClosed':True,'tunnelClosed':True,'lockdownClosed':True}}); break"
        let screen = try worker(kind: "screenshot", behavior: failure)
        XCTAssertEqual(try screen.read(cancelled: { false })["count"] as? Int, 1)
        let cleanup = screen.close()
        XCTAssertEqual(cleanup["lockdownClosed"] as? Bool, true)
        XCTAssertEqual(cleanup["connectionClosed"] as? Bool, true)
        XCTAssertEqual(cleanup["tunnelClosed"] as? Bool, true)
    }

    func testAXReplacementRetainsUnsubscribeAndTransportResultsSeparately() throws {
        for closed in [true, false] {
            let failure = "if first: emit({'event':'closed','error':'read failed','errorKind':'connection',"
                + "'cleanup':{'connectionClosed':\(closed ? "True" : "False"),'tunnelClosed':True,"
                + "'subscriptionStopAcknowledged':False}}); break"
            let success = "emit({'event':'closed','cleanup':{'connectionClosed':True,'tunnelClosed':True,"
                + "'subscriptionStopAcknowledged':True}}); break"
            let reader = try worker(behavior: failure, closeBehavior: success)
            XCTAssertEqual(try reader.read(cancelled: { false })["count"] as? Int, 1)
            let cleanup = reader.close()
            XCTAssertEqual(cleanup["subscriptionStopAcknowledged"] as? Bool, false)
            XCTAssertEqual(cleanup["connectionClosed"] as? Bool, closed)
            XCTAssertEqual(cleanup["tunnelClosed"] as? Bool, true)
        }
    }

    func testAXFailedPrewarmRetainsEarlierTunnelFailureAfterSuccessfulRead() throws {
        let startup = "if first: emit({'event':'closed','error':'unavailable','cleanup':"
            + "{'connectionClosed':True,'tunnelClosed':False}}); sys.exit(1)"
        let reader = try worker(startup: startup)
        XCTAssertThrowsError(try reader.prewarm())
        XCTAssertEqual(try reader.read(cancelled: { false })["count"] as? Int, 1)
        XCTAssertEqual(reader.close()["tunnelClosed"] as? Bool, false)
    }

    func testFailedScreenshotStartupRetainsOnlyActualCleanupFailures() throws {
        for (facts, released) in [
            ("'connectionClosed':True,'tunnelClosed':True", true),
            ("'connectionClosed':True,'tunnelClosed':False", false),
            ("'connectionClosed':False,'tunnelClosed':True,'screenshotTransportClosed':False", false),
            ("'connectionClosed':False,'tunnelClosed':True,'lockdownSessionStarted':False,"
                + "'lockdownClosed':False", false)
        ] {
            let startup = "emit({'event':'closed','error':'unavailable','cleanup':{\(facts)}}); sys.exit(1)"
            let screen = try worker(kind: "screenshot", startup: startup)
            let config = HostConfiguration(session: "s" + String(repeating: "b", count: 32),
                                           device: "test", xctestrun: "fixture", idleTimeoutSeconds: 180)
            let paths = SessionPaths(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString))
            let backend = AppleDeviceBackend(config: config, paths: paths, axpReader: nil)
            XCTAssertFalse(backend.prewarmScreenshot(screen))
            let result = backend.stop()
            let observations = try XCTUnwrap(result["observationConnections"] as? [String: Any])
            XCTAssertEqual(observations["released"] as? Bool, released)
            XCTAssertEqual(result["connectionsClosed"] as? Bool, released)
            XCTAssertEqual(result["shutdownAcknowledged"] as? Bool, released)
        }
    }
}

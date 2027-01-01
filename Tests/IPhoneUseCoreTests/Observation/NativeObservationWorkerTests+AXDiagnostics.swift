import XCTest
@testable import IPhoneUseCore

extension NativeObservationWorkerTests {
    private var hitTimeout: String {
        "emit({'event':'closed','error':'private detail','errorKind':'connection',"
            + "'axFailure':{'stage':'ax.frontmost_before','reason':'semantic_reply_timeout'},"
            + "'cleanup':{'connectionClosed':True,'tunnelClosed':True}})"
    }

    func testFirstAXTimeoutSurvivesFailedVersionHandshakeAndScreenshotFallback() throws {
        let startup = "if not first: emit({'event':'closed','errorKind':'connection','error':'AX DTX reply timed out',"
            + "'axFailure':{'stage':'ax.api_version','reason':'dtx_reply_timeout'}}); sys.exit(1)"
        let worker = try worker(startup: startup, behavior: "\(hitTimeout); break")
        let image = CapturedObservation(nodes: [], metadata: [
            "deviceID": "device", "sessionGeneration": "generation"
        ], screenshot: try screenPNG())
        let result = try AXPObservation.capture(
            device: "device", generation: "generation", read: { try worker.read(cancelled: $0) },
            screenshot: { image }, checkCancellation: {})
        XCTAssertEqual(result.screenshot, image.screenshot)
        XCTAssertTrue(result.nodes.isEmpty)
        XCTAssertEqual(result.metadata["axStatus"] as? String, "unavailable")
        XCTAssertEqual(result.metadata["axError"] as? String, "AX DTX reply timed out")
        XCTAssertEqual(result.metadata["axErrorCode"] as? String, "observation_connection_failed")
        let facts = try XCTUnwrap(result.metadata["axReadDiagnostics"] as? [String: Any])
        let first = try XCTUnwrap(facts["firstFailure"] as? [String: Any])
        XCTAssertEqual(first["stage"] as? String, "ax.frontmost_before")
        XCTAssertEqual(first["reason"] as? String, "semantic_reply_timeout")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(first["elapsedMs"] as? Double), 0)
        let retry = try XCTUnwrap(facts["reconnect"] as? [String: Any])
        XCTAssertEqual(retry["outcome"] as? String, "failed")
        XCTAssertEqual(retry["stage"] as? String, "ax.api_version")
        XCTAssertEqual(retry["reason"] as? String, "dtx_reply_timeout")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(retry["elapsedMs"] as? Double), 0)
        XCTAssertFalse(try XCTUnwrap(String(data: jsonData(facts), encoding: .utf8)).contains("private detail"))
    }

    func testRecoveredAXDiagnosticsAreLocalToOneReadAndDoNotAffectScreenshots() throws {
        for kind in ["ax", "screenshot"] {
            let worker = try worker(kind: kind, behavior: "if first: \(hitTimeout); break")
            let value = try worker.read(cancelled: { false })
            let facts = value["axReadDiagnostics"] as? [String: Any]
            if kind == "ax" {
                let reconnect = try XCTUnwrap(facts?["reconnect"] as? [String: Any])
                XCTAssertEqual(reconnect["outcome"] as? String, "succeeded")
                XCTAssertNotNil(reconnect["elapsedMs"])
            } else {
                XCTAssertNil(facts)
            }
            XCTAssertNil(try worker.read(cancelled: { false })["axReadDiagnostics"])
        }
    }

    func testUnknownAXFailureFieldsCannotInventTimeoutOrAuthorizeRecovery() throws {
        let failure = "emit({'event':'closed','error':'AX DTX reply timed out','errorKind':'future',"
            + "'axFailure':{'stage':'private path','reason':'private detail'}}); break"
        let worker = try worker(behavior: "if first: \(failure)")
        do {
            _ = try worker.read(cancelled: { false })
            XCTFail("Unknown errors must not trigger recovery")
        } catch {
            let facts = try XCTUnwrap((error as? IPhoneUseError)?.diagnostics["axReadDiagnostics"] as? [String: Any])
            let first = try XCTUnwrap(facts["firstFailure"] as? [String: Any])
            XCTAssertEqual(first["stage"] as? String, "ax.capture")
            XCTAssertEqual(first["reason"] as? String, "service_failed")
            XCTAssertEqual((facts["reconnect"] as? [String: String])?["outcome"], "not_attempted")
            XCTAssertFalse(try XCTUnwrap(String(data: jsonData(facts), encoding: .utf8)).contains("private"))
        }
    }

    func testAXPrewarmFailureIsReportedSeparatelyAndOnlyOnce() throws {
        let worker = try worker(startup: "if first: \(hitTimeout); sys.exit(1)")
        XCTAssertThrowsError(try worker.prewarm())
        let value = try worker.read(cancelled: { false })
        let facts = try XCTUnwrap(value["axReadDiagnostics"] as? [String: Any])
        XCTAssertNotNil(facts["prewarmFailure"])
        XCTAssertNil(facts["firstFailure"])
        XCTAssertNil(facts["reconnect"])
        XCTAssertNil(try worker.read(cancelled: { false })["axReadDiagnostics"])
    }
}

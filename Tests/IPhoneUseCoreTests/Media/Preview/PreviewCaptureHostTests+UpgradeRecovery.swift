import XCTest
@testable import IPhoneUseCore

extension PreviewCaptureHostTests {
    func testLostStartCanBeSettledByStoppingTheMatchingOwnedRecording() throws {
        let host = try recordingHost { RunnerRecordingConnectionStub() }
        let client = try fixtureClient { request in
            var reply = host.reply(request)
            if request["op"] as? String == "record-start" { reply["id"] = UUID().uuidString }
            return reply
        }
        XCTAssertThrowsError(try client.start(duration: 30))
        XCTAssertTrue(client.hasPendingRecording)
        let id = try XCTUnwrap(client.status().recording["recordingID"] as? String)
        let receipt = try client.stop(id: id)
        XCTAssertEqual(receipt["sinkDetached"] as? Bool, true)
        XCTAssertNil(receipt["recordingAttempt"])
        XCTAssertFalse(client.hasPendingRecording)
        XCTAssertFalse(host.media.recording.isActive)
        XCTAssertEqual(client.close()["recordingCleanupAcknowledged"] as? Bool, true)
    }

    func testHistoricalOrUnboundStopCannotSettleAnUncertainStart() throws {
        let generation = UUID().uuidString
        var attempt: String?
        let client = try fixtureClient { request in
            switch request["op"] as? String {
            case "ping": return ["ok": true, "result": ["captureGeneration": generation]]
            case "record-start":
                attempt = request["recordingAttempt"] as? String
                return ["id": UUID().uuidString, "ok": true]
            case "record-stop":
                let id = request["recordingID"] as? String
                var result: [String: Any] = ["recordingID": id!, "sinkDetached": true]
                if id != "missing" { result["recordingAttempt"] = id == "current" ? attempt : UUID().uuidString }
                return ["ok": true, "captureGeneration": generation, "result": result]
            default: XCTFail("Unexpected capture request"); return [:]
            }
        }
        XCTAssertThrowsError(try client.start(duration: 30))
        for old in ["missing", "other"] {
            _ = try client.stop(id: old)
            XCTAssertTrue(client.hasPendingRecording)
        }
        _ = try client.stop(id: "current")
        XCTAssertFalse(client.hasPendingRecording)
    }

    func testPassiveBindingRejectsAnOlderCaptureButKeepsItsRecordingRecovery() {
        var reply: [String: Any] = ["preview": ["state": "streaming"], "recording": ["recordingID": "owned"]]
        for runtime in [nil, "0.10.1", "0.11.0"] {
            reply["runtimeID"] = runtime
            let result = PreviewCaptureClient.status(reply, expected: "0.11.0")
            XCTAssertEqual(result.recording["recordingID"] as? String, "owned")
            XCTAssertEqual(result.preview["state"] as? String, runtime == "0.11.0" ? "streaming" : "unavailable")
        }
    }

    func testExplicitPreviewStartIsBoundToTheProbedGeneration() throws {
        let generation = UUID().uuidString
        let client = try fixtureClient { request in
            if request["op"] as? String == "ping" {
                return ["ok": true, "result": ["captureGeneration": generation]]
            }
            XCTAssertEqual(request["op"] as? String, "preview-start")
            XCTAssertEqual(request["version"] as? Int, 2)
            XCTAssertEqual(request["captureGeneration"] as? String, generation)
            return ["ok": true, "captureGeneration": UUID().uuidString, "result": [:]]
        }
        XCTAssertThrowsError(try client.startPreview(options: .init(port: 8765))) {
            XCTAssertEqual(($0 as? ActionFailure)?.code, "capture_generation_changed")
        }
    }
}

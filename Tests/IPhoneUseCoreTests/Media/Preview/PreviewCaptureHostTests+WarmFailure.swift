import XCTest
@testable import IPhoneUseCore

extension PreviewCaptureHostTests {
    private func warmRequest(_ host: PreviewCaptureHost, owner: String) throws -> [String: Any] {
        let preview = try host.media.reservePreview(options: .init(port: 0))
        let port = try XCTUnwrap(preview["port"] as? Int)
        _ = try host.media.stopPreview()
        return ["version": 1, "op": "preview-warm", "owner": owner, "hostPID": getpid(), "port": port]
    }

    func testBusyWarmAllowsOnlyLaterExplicitPreviewOrRecordingAfterConfirmedCleanup() throws {
        for operation in ["preview-start", "record-start"] {
            var starts = 0
            let host = try recordingHost {
                starts += 1
                if starts == 1 {
                    throw ActionFailure(code: "native_media_busy", description: "Other client is streaming",
                        possiblyExecuted: false, requiresObservation: true,
                        result: ["recordingCleanup": ["mediaStopAcknowledged": true,
                                                      "tunnelReleaseAcknowledged": true]])
                }
                return RunnerRecordingConnectionStub()
            }
            let owner = UUID().uuidString
            var request = try warmRequest(host, owner: owner)
            XCTAssertThrowsError(try host.result(request)) {
                XCTAssertEqual(($0 as? ActionFailure)?.code, "native_media_busy")
            }
            _ = try host.result(["version": 1, "op": "release-warm", "owner": owner])
            host.media.checkDisplay()
            XCTAssertNil(host.media.preview)
            XCTAssertEqual(starts, 1)
            request["op"] = operation
            request["owner"] = UUID().uuidString
            request["duration"] = 5
            let result = try host.result(request)
            XCTAssertNotNil(result[operation == "preview-start" ? "url" : "recordingID"])
            XCTAssertEqual(starts, 2)
        }
    }

    func testFailedWarmReportsUnconfirmedCleanupOnlyToItsOwner() throws {
        for field in ["mediaStopAcknowledged", "tunnelReleaseAcknowledged"] {
            var facts = ["mediaStopAcknowledged": true, "tunnelReleaseAcknowledged": true]
            facts[field] = false
            var starts = 0
            let host = try recordingHost {
                starts += 1
                throw ActionFailure(code: "native_media_busy", description: "Unconfirmed cleanup",
                                    possiblyExecuted: true, requiresObservation: true,
                                    result: ["recordingCleanup": facts])
            }
            let owner = UUID().uuidString, other = UUID().uuidString
            var request = try warmRequest(host, owner: owner)
            XCTAssertThrowsError(try host.result(request))
            request["owner"] = other
            XCTAssertThrowsError(try host.result(request))
            request["op"] = "preview-start"
            XCTAssertThrowsError(try host.result(request))
            XCTAssertEqual(starts, 1)
            let release = try host.result(["version": 1, "op": "release-warm", "owner": other])
            XCTAssertEqual(release["prewarmCleanupAcknowledged"] as? Bool, true)
            for _ in 0..<2 {
                let reply = host.reply(["version": 1, "op": "release-warm", "owner": owner])
                XCTAssertEqual(reply["ok"] as? Bool, false)
                let result = try XCTUnwrap(reply["result"] as? [String: Any])
                XCTAssertEqual(result["recordingCleanup"] as? [String: Bool], facts)
            }
        }
    }

    func testWarmupRetainsCleanupFailureEvenIfDaemonIsReplaced() throws {
        let client = try PreviewCaptureClient(device: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: client.directory) }
        let server = try JSONServer(path: client.directory.appendingPathComponent("ipc.sock").path)
        let ready = DispatchSemaphore(value: 0)
        let generation = UUID().uuidString
        server.onRequest = { request, reply in
            let warm = request["op"] as? String == "preview-warm"
            var response: [String: Any] = ["id": request["id"]!, "ok": !warm,
                                           "result": ["prewarmCleanupAcknowledged": true,
                                                      "captureGeneration": generation]]
            if warm {
                response["captureGeneration"] = generation
                response["error"] = ["code": "fixture", "message": "Lost cleanup confirmation"]
                response["possiblyExecuted"] = true
                response["result"] = ["recordingCleanup": ["mediaStopAcknowledged": false]]
            }
            reply(response) {}
        }
        server.start { ready.signal() }
        defer { server.stopAccepting() }
        XCTAssertEqual(ready.wait(timeout: .now() + 2), .success)
        let warmup = TapPreviewWarmup(media: client)
        warmup.start()
        let unavailable = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            warmup.status["state"] as? String == "unavailable"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [unavailable], timeout: 3), .completed)
        XCTAssertEqual(warmup.status["failureCode"] as? String, "fixture")
        for reason in ["stopped", "closed"] {
            XCTAssertThrowsError(try warmup.release(reason: reason)) {
                let error = $0 as? IPhoneUseError
                XCTAssertEqual(error?.code, "preview_cleanup_failed")
                let cleanup = error?.diagnostics["recordingCleanup"] as? [String: Bool]
                XCTAssertEqual(cleanup?["mediaStopAcknowledged"], false)
            }
        }
    }
}

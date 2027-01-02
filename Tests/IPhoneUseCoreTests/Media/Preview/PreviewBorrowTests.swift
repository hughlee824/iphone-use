import XCTest
@testable import IPhoneUseCore

extension NativePreviewTests {
    func testNoPrewarmBorrowsLivePreviewWithoutStartingOrStoppingIt() throws {
        let client = try PreviewCaptureClient(device: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: client.directory) }
        let warmup = TapPreviewWarmup(media: client, prewarm: false)
        warmup.start()
        XCTAssertNil(warmup.frameForTap())
        XCTAssertEqual(warmup.status["state"] as? String, "passive")
        try withBorrowablePreview(client) { status in
            try self.checkBorrowAndReplacement(warmup, status: status)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: client.directory.appendingPathComponent("ipc.sock").path))
    }

    private func withBorrowablePreview(_ client: PreviewCaptureClient, body: ([String: Any]) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = try PreviewService(directory: directory, port: 0)
        try service.start()
        defer { service.stop(); try? FileManager.default.removeItem(at: directory) }
        let preview = try NativePreview(port: 0)
        defer { preview.close() }
        let entry = try service.queue.sync {
            try service.registry.attach(device: client.device, owner: UUID().uuidString, url: preview.url,
                                        now: ProcessInfo.processInfo.systemUptime)
        }
        try withPreviewReceiver { receiver, send in
            let display = try previewDisplay(backlight: "activeOn")
            preview.attach(receiver, display: display)
            send(1)
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                receiver.snapshots?.previewFrame() != nil
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 2), .completed)
            let status: [String: Any] = ["state": "streaming", "mediaHealthy": true, "generation": preview.generation,
                "url": "http://127.0.0.1:\(service.port)/v/\(entry.token)/"]
            try body(status)
        }
    }

    private func checkBorrowAndReplacement(_ warmup: TapPreviewWarmup, status: [String: Any]) throws {
        warmup.useExisting(status, explicitlyOpened: true)
        let borrowed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            warmup.frameForTap() != nil
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [borrowed], timeout: 2), .completed)
        let original = try XCTUnwrap(warmup.frameForTap())
        warmup.invalidate(original)
        warmup.useExisting(status)
        let rebound = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            warmup.frameForTap() != nil
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [rebound], timeout: 2), .completed)
        let replacement = try XCTUnwrap(warmup.frameForTap())
        XCTAssertFalse(original.state === replacement.state)
        warmup.invalidate(original, rediscover: true)
        XCTAssertTrue(warmup.frameForTap()?.state === replacement.state)
        warmup.invalidate(replacement, rediscover: true)
        try warmup.release(reason: "stopped")
        warmup.useExisting(status)
        XCTAssertNil(warmup.frameForTap())
        XCTAssertEqual(warmup.status["state"] as? String, "stopped")
        XCTAssertNotNil(try PreparedPreviewFrame(status: status))
    }

    func testBusyWarmupCanBindLaterStreamBeforeFirstGestureWithoutReacquiringIt() throws {
        let client = try PreviewCaptureClient(device: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: client.directory) }
        try withBorrowablePreview(client) { status in
            let generation = UUID().uuidString
            let server = try JSONServer(path: client.directory.appendingPathComponent("ipc.sock").path)
            let ready = self.expectation(description: "Borrow fixture started")
            var opens = 0, reads = 0
            server.onRequest = { request, reply in
                var response: [String: Any] = ["id": request["id"]!, "ok": true]
                switch request["op"] as? String {
                case "ping":
                    response["result"] = ["captureGeneration": generation]
                case "preview-warm":
                    opens += 1
                    response["ok"] = false
                    response["captureGeneration"] = generation
                    response["possiblyExecuted"] = false
                    response["error"] = ["code": "native_media_busy", "message": "Busy"]
                    response["result"] = ["recordingCleanup": ["mediaStopAcknowledged": true,
                                                              "tunnelReleaseAcknowledged": true]]
                case "status":
                    reads += 1
                    let view = reads == 1 ? ["state": "waiting"] : status
                    response["result"] = ["preview": view]
                default: XCTFail("Borrowed media must not be stopped")
                }
                reply(response) {}
            }
            server.start { ready.fulfill() }
            defer { server.stopAccepting() }
            self.wait(for: [ready], timeout: 3)
            let warmup = TapPreviewWarmup(media: client)
            warmup.start()
            let attached = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                warmup.status["state"] as? String == "ready"
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [attached], timeout: 4), .completed)
            XCTAssertNil(warmup.status["failureCode"])
            XCTAssertEqual(warmup.frameForTap()?.state.generation, status["generation"] as? String)
            try warmup.release(reason: "closed")
            XCTAssertEqual(opens, 1)
            XCTAssertEqual(reads, 2)
            XCTAssertNotNil(try PreparedPreviewFrame(status: status))
        }
    }
}

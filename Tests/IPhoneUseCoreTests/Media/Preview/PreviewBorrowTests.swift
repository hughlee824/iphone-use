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
        XCTAssertFalse(FileManager.default.fileExists(atPath: client.directory.appendingPathComponent("ipc.sock").path))
    }
}

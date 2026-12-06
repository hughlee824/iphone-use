import XCTest
@testable import IPhoneUseCore

extension PreviewCaptureHostTests {
    private func warmViewer(_ host: PreviewCaptureHost) throws -> ([String: Any], String) {
        let reserved = try host.media.reservePreview(options: .init(port: 0))
        let port = try XCTUnwrap(reserved["port"] as? Int)
        _ = try host.media.stopPreview()
        let generation = try XCTUnwrap(host.result(["version": 1, "op": "ping"])["captureGeneration"] as? String)
        var request = try CaptureSessionProcess.fields(generation: generation)
        request["owner"] = UUID().uuidString
        request["version"] = 2
        request["op"] = "preview-warm"
        request["port"] = port
        let result = try host.result(request)
        XCTAssertEqual(result["ownsWarmPreview"] as? Bool, true)
        let lease = try XCTUnwrap(result["viewerLease"] as? String)
        XCTAssertNotNil(UUID(uuidString: lease))
        return (request, lease)
    }

    func testViewerLeaseBoundToWarmOwnerAndLostOnSameStreamPromotion() throws {
        let host = try recordingHost { RunnerRecordingConnectionStub() }
        let (warm, lease) = try warmViewer(host)
        var request = warm
        let source = try XCTUnwrap(host.media.preview)
        let stream = source.queue.sync { source.generation }
        request["op"] = "viewer-status"
        XCTAssertEqual(try host.result(request)["viewerLease"] as? String, lease)
        var borrower = request
        borrower["owner"] = UUID().uuidString
        XCTAssertThrowsError(try host.result(borrower))
        borrower["op"] = "preview-warm"
        XCTAssertNil(try host.result(borrower)["viewerLease"])
        XCTAssertEqual(try host.result(request)["viewerLease"] as? String, lease)
        XCTAssertNil(host.media.previewStatus["viewerLease"])
        borrower["op"] = "preview-start"
        XCTAssertNil(try host.result(borrower)["viewerLease"])
        XCTAssertThrowsError(try host.result(request))
        request["op"] = "release-warm"
        _ = try host.result(request)
        XCTAssertTrue(source === host.media.preview)
        XCTAssertEqual(source.queue.sync { source.generation }, stream)
        XCTAssertNil(source.queue.sync { source.viewerLease })
    }

    private func http(_ address: String) throws -> HTTPURLResponse {
        let done = expectation(description: "viewer HTTP")
        var reply: HTTPURLResponse?
        URLSession.shared.dataTask(with: try XCTUnwrap(URL(string: address))) { _, response, _ in
            reply = response as? HTTPURLResponse
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 4)
        return try XCTUnwrap(reply)
    }

    func testSameStreamPromotionRejectsOnlyTaggedViewerLongPolls() throws {
        let host = try recordingHost { RunnerRecordingConnectionStub() }
        let (request, lease) = try warmViewer(host)
        let source = try XCTUnwrap(host.media.preview)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pv-" + UUID().uuidString.prefix(8))
        let service = try PreviewService(directory: root, port: 0)
        try service.start()
        defer { service.stop(); try? FileManager.default.removeItem(at: root) }
        let entry = try service.queue.sync {
            try service.registry.attach(device: "phone", owner: UUID().uuidString, url: source.url,
                                        now: ProcessInfo.processInfo.systemUptime)
        }
        let url = "http://127.0.0.1:\(service.port)/v/\(entry.token)/"
        let header = "X-Preview-Viewer-Lease"
        XCTAssertNil(try http(url + "state").value(forHTTPHeaderField: header))
        let active = try http(url + "state?viewerLease=" + lease)
        XCTAssertEqual(active.statusCode, 200)
        XCTAssertEqual(active.value(forHTTPHeaderField: header), lease)
        for bad in ["", UUID().uuidString, lease + "&viewerLease=" + lease] {
            XCTAssertEqual(try http(url + "state?viewerLease=" + bad).statusCode, 403)
        }
        try checkPromotion(host, source: source, url: url, request: request, lease: lease)
        for path in ["state", "bezel", "frame", "gestures"] {
            XCTAssertEqual(try http(url + path + "?viewerLease=" + lease).statusCode, 403)
        }
        XCTAssertEqual(try http(url + "state").statusCode, 200)
    }

    private func checkPromotion(_ host: PreviewCaptureHost, source: NativePreview, url: String,
                                request: [String: Any], lease: String) throws {
        let done = expectation(description: "queued viewer and browser requests")
        done.expectedFulfillmentCount = 3
        for (path, expected) in [("frame", 403), ("gestures", 403), ("gestures", 200)] {
            let query = "?after=0" + (expected == 403 ? "&viewerLease=" + lease : "")
            URLSession.shared.dataTask(with: try XCTUnwrap(URL(string: url + path + query))) { _, response, _ in
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, expected)
                done.fulfill()
            }.resume()
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.8
        func pending() -> Bool {
            source.queue.sync { source.waiting.count == 1 && source.waitingGestures.count == 2 }
        }
        while !pending(), ProcessInfo.processInfo.systemUptime < deadline { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertTrue(pending())
        var promote = request
        promote["op"] = "preview-start"
        _ = try host.result(promote)
        wait(for: [done], timeout: 4)
    }
}

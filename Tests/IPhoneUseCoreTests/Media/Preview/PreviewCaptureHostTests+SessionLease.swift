import XCTest
@testable import IPhoneUseCore

extension PreviewCaptureHostTests {
    private func leaseFixture(_ host: PreviewCaptureHost) throws -> (SessionPreviewLease, Int) {
        let port = try XCTUnwrap(host.media.reservePreview(options: .init(port: 0))["port"] as? Int)
        _ = try host.media.stopPreview()
        let client = try fixtureClient { host.reply($0) }
        return (SessionPreviewLease(media: client, showViewer: false), port)
    }

    private func acquire(_ lease: SessionPreviewLease, port: Int, owned: Bool) {
        lease.start(port: port, waitForURL: true) { result in
            switch result {
            case .success(let status): XCTAssertEqual(status["ownsWarmPreview"] as? Bool, owned)
            case .failure(let error): XCTFail("Unexpected warm failure: \(error)")
            }
        }
    }

    func testReleaseReportsActualStreamAcrossTakeoverStopAndReplacement() throws {
        for owned in [true, false] {
            for change in ["preserve", "stop", "replace"] {
                let host = try recordingHost { RunnerRecordingConnectionStub() }
                let (lease, port) = try leaseFixture(host)
                let start: [String: Any] = ["op": "preview-start", "version": 1, "port": port]
                if !owned { _ = try host.result(start) }
                acquire(lease, port: port, owned: owned)
                if change == "preserve" {
                    _ = try host.result(start)
                } else {
                    _ = try host.result(["op": "preview-stop", "version": 1])
                    if change == "replace" { _ = try host.result(start) }
                }
                let current = host.media.preview?.generation
                XCTAssertEqual(try lease.release(), change == "preserve" ? "preserved" : "ended")
                XCTAssertEqual(host.media.preview?.generation, current)
                XCTAssertEqual(current == nil, change == "stop")
            }
        }
    }

    func testOldAcknowledgementCannotClaimOriginalStreamPreserved() throws {
        let capture = UUID().uuidString
        let client = try fixtureClient { request in
            var result: [String: Any] = [:]
            switch request["op"] as? String {
            case "ping": result = ["captureGeneration": capture, "runtimeID": UpgradeRuntime.identity]
            case "preview-warm": result = ["ownsWarmPreview": true, "generation": "\(UUID()):0"]
            case "release-warm": result = ["prewarmCleanupAcknowledged": true]
            default: XCTFail("Unexpected media operation")
            }
            return ["ok": true, "captureGeneration": capture, "result": result]
        }
        let lease = SessionPreviewLease(media: client, showViewer: false)
        acquire(lease, port: 8765, owned: true)
        XCTAssertEqual(try lease.release(), "unknown")
    }

    func testExplicitStopCannotStopAnIndependentRestartBetweenRequests() throws {
        let host = try recordingHost { RunnerRecordingConnectionStub() }
        let port = try XCTUnwrap(host.media.reservePreview(options: .init(port: 0))["port"] as? Int)
        _ = try host.media.stopPreview()
        let stopped = expectation(description: "Exactly one stop")
        stopped.assertForOverFulfill = true
        let client = try fixtureClient { request in
            let response = host.reply(request)
            if let operation = request["op"] as? String, ["release-warm", "preview-stop"].contains(operation) {
                XCTAssertEqual(operation, "preview-stop")
                XCTAssertNotNil(request["captureGeneration"])
                XCTAssertNil(host.media.preview)
                // A second client takes the free port before the first caller receives its reply.
                let start: [String: Any] = ["op": "preview-start", "version": 1, "port": port]
                XCTAssertEqual(host.reply(start)["ok"] as? Bool, true)
                stopped.fulfill()
            }
            return response
        }
        let lease = SessionPreviewLease(media: client, showViewer: false)
        acquire(lease, port: port, owned: true)
        let before = try XCTUnwrap(host.media.preview?.generation)
        XCTAssertEqual(try lease.stopPreview()["state"] as? String, "stopped")
        wait(for: [stopped], timeout: 2)
        let replacement = try XCTUnwrap(host.media.preview?.generation)
        XCTAssertNotEqual(before, replacement)
        XCTAssertEqual(try lease.release(), "released")
        XCTAssertEqual(host.media.preview?.generation, replacement)
    }
}

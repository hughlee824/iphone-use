import XCTest
@testable import IPhoneUseCore

extension AXPObservationTests {
    func testSelectedScreenshotKeepsPixelsReadinessAndActualTimesEvenIfAXFails() throws {
        let image = try screenshot()
        var metadata = image.metadata
        metadata["captureStartedAt"] = 1.0
        metadata["captureCompletedAt"] = 2.0
        metadata["postActionStability"] = ["stable": true, "comparison": ["changedPixels": 6]]
        let selected = CapturedObservation(nodes: [], metadata: metadata, screenshot: image.screenshot)
        for unavailable in [false, true] {
            var calls = 0
            let observation = try AXPObservation.captureSelected(selected, device: "device", generation: "generation",
                read: {
                    calls += 1
                    if unavailable { throw IPhoneUseError("ax_unavailable", "test") }
                    return self.payload()
                }, checkCancellation: {})
            XCTAssertEqual(calls, 1)
            XCTAssertEqual(observation.screenshot, image.screenshot)
            XCTAssertEqual(observation.nodes.isEmpty, unavailable)
            let diagnostics = try XCTUnwrap(observation.metadata["postActionStability"] as? [String: Any])
            XCTAssertEqual((diagnostics["comparison"] as? [String: Int])?["changedPixels"], 6)
            XCTAssertEqual(observation.stabilityReceipt as? [String: Bool], ["stable": true])
            let intervals = try XCTUnwrap(observation.metadata["observationAcquisition"] as? [String: Any])
            XCTAssertEqual(intervals["strategy"] as? String, "selected_frame_then_ax")
            XCTAssertEqual(intervals["screenshot"] as? [String: Double], ["startedAt": 1, "finishedAt": 2])
            XCTAssertEqual(intervals["intervalsOverlap"] as? Bool, false)
        }
    }

    func testSelectedExportOverlapsAXAndPreservesTheEarlierFrameInterval() throws {
        let image = try screenshot()
        var metadata = image.metadata
        metadata["captureStartedAt"] = 1.0
        metadata["captureCompletedAt"] = 2.0
        let pin = CapturedObservation(nodes: [], metadata: metadata, screenshot: image.screenshot)
        for axFirst in [true, false] {
            let reading = DispatchSemaphore(value: 0), exporting = DispatchSemaphore(value: 0)
            let axDone = DispatchSemaphore(value: 0), exported = DispatchSemaphore(value: 0)
            let result = try AXPObservation.captureParallelSelected(device: "device", generation: "generation",
                read: { _ in
                    reading.signal()
                    XCTAssertEqual(exporting.wait(timeout: .now() + 2), .success)
                    if !axFirst { XCTAssertEqual(exported.wait(timeout: .now() + 2), .success) }
                    defer { axDone.signal() }
                    return self.payload()
                }, export: {
                    exporting.signal()
                    XCTAssertEqual(reading.wait(timeout: .now() + 2), .success)
                    if axFirst { XCTAssertEqual(axDone.wait(timeout: .now() + 2), .success) }
                    defer { exported.signal() }
                    return pin
                }, checkCancellation: {})
            XCTAssertEqual(result.screenshot, pin.screenshot)
            XCTAssertEqual(result.nodes.count, 3)
            let acquisition = try XCTUnwrap(result.metadata["observationAcquisition"] as? [String: Any])
            XCTAssertEqual(acquisition["intervalsOverlap"] as? Bool, false)
            XCTAssertEqual(acquisition["screenshot"] as? [String: Double], ["startedAt": 1, "finishedAt": 2])
        }
    }

    func testRejectedPreviewExportDrainsAXBeforeFallback() throws {
        let started = DispatchSemaphore(value: 0), drained = NativeCancellation()
        XCTAssertThrowsError(try AXPObservation.captureParallelSelected(device: "device", generation: "generation",
            read: { cancelled in
                defer { drained.cancel() }
                started.signal()
                let deadline = ProcessInfo.processInfo.systemUptime + 2
                while !cancelled(), ProcessInfo.processInfo.systemUptime < deadline {
                    Thread.sleep(forTimeInterval: 0.001)
                }
                XCTAssertTrue(cancelled())
                throw IPhoneUseError("ax_cancelled", "Stopped")
            }, export: {
                XCTAssertEqual(started.wait(timeout: .now() + 2), .success)
                throw PreviewSampleClient.unavailable
            }, checkCancellation: {})) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, PreviewSampleClient.unavailable.code)
        }
        XCTAssertTrue(drained.isCancelled)
    }
}

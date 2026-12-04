import XCTest
@testable import IPhoneUseCore

extension NativePreviewResolutionTests {
    func testMissedReducedFrameSurvivesRTPGapInNextFullSizeFrameWatermark() throws {
        let buffer = try pixels(activeWidth: 64, activeHeight: 128)
        let full = NativeDecodedVideoFrame(pixels: buffer, nativeWidth: 48, nativeHeight: 96)
        let low = NativeDecodedVideoFrame(
            pixels: buffer, nativeWidth: 48, nativeHeight: 96, activeWidth: 32, activeHeight: 48)
        let stream = NativeVideoSnapshot(decode: { $0.timestamp == 2 ? low : full }, resetDecoder: {})
        defer { stream.close() }

        // This decoder-side observer supplies the ground truth even though the sampler misses frame 2.
        var reducedCompletedAt: Double?
        stream.setMotionObserver(UUID()) { frame in
            if frame.image.isReducedResolution { reducedCompletedAt = frame.completedAt }
        }
        func sendAndDrain(_ sequence: UInt8) {
            stream.receive(geometryPacket(sequence), at: ProcessInfo.processInfo.systemUptime)
            let deadline = ProcessInfo.processInfo.systemUptime + 2
            while stream.status()["pendingBytes"] as? Int != 0, ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval: 0.002)
            }
            XCTAssertEqual(stream.status()["pendingBytes"] as? Int, 0)
        }
        sendAndDrain(1)
        let first = try XCTUnwrap(stream.previewFrame())
        XCTAssertNil(first.lastReducedCompletedAt)
        sendAndDrain(2)
        sendAndDrain(4) // Missing RTP sequence 3 damages this unit and clears both cached frames.
        XCTAssertEqual(stream.status()["discontinuities"] as? Int, 1)
        XCTAssertNil(stream.previewFrame(includeReducedResolution: true))

        sendAndDrain(5) // Fresh IDR permits the decoder to publish full-size pixels again.
        let recovered = try XCTUnwrap(stream.previewFrame())
        XCTAssertEqual(recovered.timestamp, 5)
        XCTAssertFalse(recovered.image.isReducedResolution)
        let expected = try XCTUnwrap(reducedCompletedAt)
        XCTAssertGreaterThan(expected, first.completedAt)
        XCTAssertLessThan(expected, recovered.completedAt)
        XCTAssertEqual(recovered.lastReducedCompletedAt, expected)
    }
}

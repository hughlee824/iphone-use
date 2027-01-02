import XCTest
@testable import IPhoneUseCore

extension NativePostActionStabilityTests {
    func testPreviewWindowRestartsOnChangedPixelsAndSkippedDecodedFrame() throws {
        let before = try frame(0), after = try frame(200)
        var clock = 0.0, count = 0
        let result = try NativePostActionStability.capture(policy: .previewWindow, previewGeneration: "preview",
            now: { clock }, checkCancellation: {}, sample: { _ in
                count += 1
                // Color changes at frame 3, then frame 5 skips a decoder sequence.
                let source = count < 3 ? before : after
                let decoded = Double(count) * 0.04
                clock = decoded + 0.015
                var metadata = source.metadata
                metadata["captureSource"] = "preview_decoded_frame"
                metadata["previewGeneration"] = "preview"
                metadata["previewFrameCompletedUptime"] = decoded
                metadata["previewFrameSequence"] = count < 5 ? count : count + 1
                return CapturedObservation(nodes: [], metadata: metadata, screenshot: source.screenshot)
            })
        XCTAssertEqual(count, 8)
        XCTAssertEqual(facts(result)["stable"] as? Bool, true)
        XCTAssertEqual(facts(result)["consecutiveFrames"] as? Int, 4)
        XCTAssertEqual(try XCTUnwrap(facts(result)["stableForMs"] as? Double), 120, accuracy: 0.001)
    }

    func testDecodeSilenceAndComparisonTimeCannotCompletePreviewWindow() throws {
        let source = try frame()
        let times = [0.01, 0.15, 0.19, 0.23, 0.27]
        var index = 0, clock = 0.0
        let result = try NativePostActionStability.capture(policy: .previewWindow, previewGeneration: "preview",
            now: { clock }, checkCancellation: {}, sample: { _ in
                guard index < times.count else { throw IPhoneUseError("capture_timeout", "Fixture complete") }
                let decoded = times[index]
                // Comparison stalls on the third frame, but the decoded frames span only 40 ms since the gap.
                clock = max(clock, decoded + (index == 2 ? 0.2 : 0.001))
                var metadata = source.metadata
                metadata["captureSource"] = "preview_decoded_frame"
                metadata["previewGeneration"] = "preview"
                metadata["previewFrameSequence"] = index + 1
                metadata["previewFrameCompletedUptime"] = decoded
                index += 1
                return CapturedObservation(nodes: [], metadata: metadata, screenshot: source.screenshot)
            })
        XCTAssertEqual(index, times.count)
        XCTAssertEqual(facts(result)["stable"] as? Bool, true)
        XCTAssertEqual(try XCTUnwrap(facts(result)["stableForMs"] as? Double), 120, accuracy: 0.001)
    }

    func testPreviewSelectsANewFrameAtFloorWithoutRestartingAnEstablishedWindow() throws {
        let result = try replayFloor(changeAt: nil, last: 8)
        XCTAssertEqual(result.metadata["previewFrameSequence"] as? Int, 6)
        XCTAssertEqual(facts(result)["stable"] as? Bool, true)
    }

    func testPixelChangeJustBeforeFloorRestartsTheWindow() throws {
        let result = try replayFloor(changeAt: 5, last: 10)
        XCTAssertEqual(result.metadata["previewFrameSequence"] as? Int, 8)
        XCTAssertEqual(facts(result)["stable"] as? Bool, true)
    }

    func testTimeoutCannotPublishAPreFloorFrame() throws {
        XCTAssertThrowsError(try replayFloor(changeAt: nil, last: 5)) { error in
            XCTAssertEqual((error as? IPhoneUseError)?.code, "post_action_capture_timeout")
        }
        let incomplete = try replayFloor(changeAt: 5, last: 6)
        XCTAssertEqual(incomplete.metadata["previewFrameSequence"] as? Int, 6)
        XCTAssertEqual(facts(incomplete)["stable"] as? Bool, false)
    }

    private func replayFloor(changeAt: Int?, last: Int) throws -> CapturedObservation {
        let before = try frame(0), after = try frame(200)
        var count = 0, clock = 0.0
        return try NativePostActionStability.capture(policy: .previewWindow, previewGeneration: "preview",
            earliestFirstPacket: 0.19, now: { clock }, checkCancellation: {}, sample: { _ in
                guard count < last else { throw IPhoneUseError("capture_timeout", "End of recorded frames") }
                count += 1
                let source = count >= (changeAt ?? Int.max) ? after : before
                let decoded = Double(count) * 0.04
                clock = decoded + 0.02
                var metadata = source.metadata
                metadata["captureSource"] = "preview_decoded_frame"
                metadata["previewGeneration"] = "preview"
                metadata["previewFrameSequence"] = count
                metadata["previewFrameCompletedUptime"] = decoded
                metadata["captureStartedUptime"] = decoded - 0.015
                return CapturedObservation(nodes: [], metadata: metadata, screenshot: source.screenshot)
            })
    }

    func testPreviewFloorTracksReleaseTimeIndependentlyOfEarlierChecks() throws {
        let check: [String: Any] = ["captureSource": "instruments_screenshot",
                                    "stage": "before_input", "inTime": true, "screenGuard": ["accepted": true]]
        var facts: [String: Any] = ["hostCompletedUptime": 5.0, "contactReleaseQueued": true]
        func request() -> PreviewTapRequest? {
            PreviewTapRequest(actionResult: facts, rotation: "rot0", context: screenTestContext(), ignoring: nil)
        }
        XCTAssertEqual(try XCTUnwrap(request()).earliestFirstPacket, 5.4, accuracy: 0.000_001)
        facts["preInputChecks"] = [check]
        XCTAssertEqual(try XCTUnwrap(request()).earliestFirstPacket, 5.4, accuracy: 0.000_001)
        facts["preInputChecks"] = [check, check.merging(["inTime": false]) { _, new in new }]
        XCTAssertEqual(try XCTUnwrap(request()).earliestFirstPacket, 5.4, accuracy: 0.000_001)
        facts["hostCompletedUptime"] = 8.0
        XCTAssertEqual(try XCTUnwrap(request()).earliestFirstPacket, 8.4, accuracy: 0.000_001)
        facts["contactReleaseQueued"] = false
        XCTAssertNil(request())
    }
}

import XCTest
@testable import IPhoneUseCore
import IPhoneUseRunnerSupport

extension NativePostActionStabilityTests {
    private var movie: CGRect { CGRect(x: 20, y: 80, width: 150, height: 110) }

    private func previewReplay(
        _ frames: [CapturedObservation], sequences: [Int]? = nil, gapAtEnd: Double = 0,
        floor: Double? = nil
    ) throws -> [String: Any] {
        var count = 0, clock = 0.0
        let result = try NativePostActionStability.capture(policy: .previewWindow, previewGeneration: "film",
            earliestFirstPacket: floor, sourceContext: screenTestContext(), persistentRegion: ScreenRect(movie),
            now: { clock }, checkCancellation: {}, sample: { _ in
                guard count < frames.count else {
                    clock += gapAtEnd
                    throw IPhoneUseError("capture_timeout", "End of decoded fixture stream")
                }
                let source = frames[count]
                clock += 0.04
                var metadata = source.metadata
                metadata["captureSource"] = "preview_decoded_frame"
                metadata["previewGeneration"] = "film"
                metadata["previewFrameCompletedUptime"] = clock
                metadata["captureStartedUptime"] = clock - 0.005
                metadata["previewFrameSequence"] = sequences?[count] ?? count + 1
                count += 1
                return CapturedObservation(nodes: [], metadata: metadata, screenshot: source.screenshot)
            })
        return facts(result)
    }

    private func movingFrames(count: Int = 8, extra: (Int) -> [(CGRect, [UInt8])] = { _ in [] }) throws
        -> [CapturedObservation] {
        try (0..<count).map { index in
            let shade = UInt8(index * 22)
            return try phoneFrame(patches: [(movie, [shade, shade, shade])] + extra(index))
        }
    }

    func testMovieCanOnlyProveStableOutsideItsBoxAfterButtonStops() throws {
        let button = CGRect(x: 40, y: 350, width: 140, height: 44)
        let inputs = try movingFrames { [(button, $0 < 2 ? [20, 20, 20] : [220, 220, 220])] }
        let status = try previewReplay(inputs)
        XCTAssertEqual(status["stable"] as? Bool, false)
        XCTAssertEqual(status["reason"] as? String, "stable_outside_dynamic_region")
        XCTAssertEqual(status["stableOutsideRegion"] as? Bool, true)
        XCTAssertEqual(status["samples"] as? Int, 6)
        XCTAssertEqual(try XCTUnwrap(status["stableOutsideForMs"] as? Double), 120, accuracy: 0.01)
        let bounds = try XCTUnwrap(status["dynamicRegionPoints"] as? [String: Double])
        XCTAssertEqual(bounds, ["x": 20, "y": 80, "width": 150, "height": 110])
        XCTAssertEqual(status["automaticReplayAllowed"] as? Bool, false)
    }

    func testFrozenMovieWithStillPageUsesWholeFrameSuccessAndHonorsFloor() throws {
        let still = try phoneFrame(patches: [(movie, [0, 0, 0])])
        let status = try previewReplay(Array(repeating: still, count: 8), floor: 0.20)
        XCTAssertEqual(status["stable"] as? Bool, true)
        XCTAssertEqual(status["samples"] as? Int, 6)
        XCTAssertNil(status["dynamicRegionPoints"])
        let gated = try previewReplay(movingFrames(count: 7), floor: 0.20)
        XCTAssertEqual(gated["samples"] as? Int, 6)
        XCTAssertEqual(gated["reason"] as? String, "stable_outside_dynamic_region")
    }

    func testMovieThatStopsAfterActionGetsAWholeFrameVerdict() throws {
        let initial = try phoneFrame(patches: [(movie, [0, 0, 0])])
        let stopped = try phoneFrame(patches: [(movie, [180, 180, 180])])
        let status = try previewReplay([initial] + Array(repeating: stopped, count: 5))
        XCTAssertEqual(status["samples"] as? Int, 5)
        XCTAssertEqual(status["reason"] as? String, "stable")
        XCTAssertNil(status["dynamicRegionPoints"])
    }

    func testExpansionOrPageMotionRevokesFrozenRegionEvenIfItLaterShrinks() throws {
        for rect in [CGRect(x: movie.maxX, y: movie.minY, width: 6, height: 60),
                     CGRect(x: 8, y: 400, width: 370, height: 350)] {
            let frames = try movingFrames { index in index == 1 ? [(rect, [0, 0, 0])] : [] }
            let status = try previewReplay(frames)
            XCTAssertEqual(status["reason"] as? String, "dynamic_or_transitioning")
            XCTAssertNil(status["dynamicRegionPoints"])
        }
    }

    func testSlowFadeOutsideMovieAccumulatesAgainstFixedAnchor() throws {
        let label = CGRect(x: 24, y: 400, width: 90, height: 16)
        let source = try movingFrames(count: 10) { index in
            let shade = UInt8(120 + 2 * min(index, 5))
            return [(label, [shade, shade, shade])]
        }
        let status = try previewReplay(source)
        XCTAssertEqual(status["reason"] as? String, "stable_outside_dynamic_region")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(status["samples"] as? Int), 8)
    }

    func testMissingFramesCannotBeLabeledAsMotionOrUsedAsExteriorEvidence() throws {
        let frames = try movingFrames()
        let dropped = try previewReplay(frames, sequences: [1, 2, 3, 5, 6, 7, 8, 9])
        XCTAssertEqual(dropped["reason"] as? String, "dynamic_or_transitioning")
        XCTAssertNil(dropped["dynamicRegionPoints"])
        let broken = try previewReplay(frames, sequences: [1, 3, 5, 7, 9, 11, 13, 15])
        XCTAssertEqual(broken["reason"] as? String, "insufficient_capture_evidence")
        let silent = try previewReplay(Array(frames.prefix(2)), gapAtEnd: 1.5)
        XCTAssertEqual(silent["reason"] as? String, "insufficient_capture_evidence")
    }
}

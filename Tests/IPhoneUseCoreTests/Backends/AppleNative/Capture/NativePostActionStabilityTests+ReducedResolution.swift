import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

extension NativePostActionStabilityTests {
    // nil represents a decoded picture that is unsuitable for comparison. The comparable
    // samples deliberately have adjacent sequence numbers so that the event itself must reset the window.
    private func replayResolutionChanges(_ pictures: [CapturedObservation?], region: ScreenRect? = nil,
                                         floor: Double? = nil, homeChanged: ((FrameFingerprint) throws -> Bool)? = nil)
        throws -> CapturedObservation {
        var clock = 0.0, index = 0, sequence = 0
        return try NativePostActionStability.capture(
            policy: .previewWindow, previewGeneration: "stream", earliestFirstPacket: floor,
            sourceContext: region == nil ? nil : screenTestContext(), persistentRegion: region,
            homeChanged: homeChanged, now: { clock }, pause: { clock += $0 }, checkCancellation: {},
            sample: { deadline in
                XCTAssertEqual(deadline, 1.5, accuracy: 0.000_001)
                guard index < pictures.count else {
                    clock = deadline
                    throw IPhoneUseError("capture_timeout", "End of fixture")
                }
                let picture = pictures[index]
                index += 1
                clock = Double(index) * 0.035
                guard let picture else { throw PreviewSampleInterruption.reducedResolution }
                sequence += 1
                var metadata = picture.metadata
                metadata["captureSource"] = "preview_decoded_frame"
                metadata["previewGeneration"] = "stream"
                metadata["previewFrameCompletedUptime"] = clock
                metadata["captureStartedUptime"] = clock - 0.001
                metadata["previewFrameSequence"] = sequence
                return CapturedObservation(nodes: [], metadata: metadata, screenshot: picture.screenshot)
            })
    }

    func testReducedResolutionRestartsWholeWindowAtEveryRecovery() throws {
        let src = try frame()
        let selected = try replayResolutionChanges([src, src, nil, src, src, nil, src, src, src, src])
        XCTAssertEqual(selected.metadata["previewFrameSequence"] as? Int, 8)
        let status = facts(selected)
        XCTAssertEqual(status["stable"] as? Bool, true)
        XCTAssertEqual(status["consecutiveFrames"] as? Int, 4)
        XCTAssertEqual(try XCTUnwrap(status["stableForMs"] as? Double), 105, accuracy: 0.001)
    }

    func testReducedResolutionCannotPublishOldFrameOrPartialRecoveredWindowAtDeadline() throws {
        let src = try frame()
        for pictures: [CapturedObservation?] in [[nil, nil], [src, src, nil, nil], [src, src, nil, src, src, src]] {
            XCTAssertThrowsError(try replayResolutionChanges(pictures)) { error in
                XCTAssertEqual((error as? IPhoneUseError)?.code, "post_action_capture_timeout")
            }
        }
        // A regular sampling timeout with no resolution interruption still delivers the latest frame as unsettled.
        let original = try replayResolutionChanges([src, src])
        XCTAssertEqual(original.metadata["previewFrameSequence"] as? Int, 2)
        XCTAssertEqual(facts(original)["stable"] as? Bool, false)
    }

    func testHomeIgnoresTransientChangeThatReturnsToOriginalBeforeSelection() throws {
        let first = try frame(0), original = try frame(), final = try frame(200)
        let hash = try original.fingerprint().hash
        let changed: (FrameFingerprint) -> Bool = { $0.hash != hash }
        let transient: [CapturedObservation?] = [first] + Array(repeating: original, count: 14)
        let selected = try replayResolutionChanges(transient + Array(repeating: final, count: 4),
                                                   floor: 0.4, homeChanged: changed)
        XCTAssertEqual(selected.metadata["previewFrameSequence"] as? Int, 19)
        XCTAssertEqual(selected.screenshot, final.screenshot)
        XCTAssertEqual(facts(selected)["stable"] as? Bool, true)
        XCTAssertThrowsError(try replayResolutionChanges(transient, floor: 0.4, homeChanged: changed))
        // The last eligible frame also needs proof when it never became stable.
        let last: [CapturedObservation?] = Array(repeating: first, count: 11) + [original]
        XCTAssertThrowsError(try replayResolutionChanges(last, floor: 0.4, homeChanged: changed))
    }

    func testHomeAtOriginalDeadlineCanRefreshFromRecoveredMotionWithoutClaimingStability() throws {
        let light = try frame(200), dark = try frame(0)
        let motion: [CapturedObservation?] = [dark, light, dark, light]
        let recovered = Array(repeating: nil, count: 38) + motion
        XCTAssertThrowsError(try replayResolutionChanges(recovered))
        let selected = try replayResolutionChanges(recovered, floor: 0.4, homeChanged: { _ in true })
        XCTAssertEqual(selected.metadata["previewFrameSequence"] as? Int, 4)
        XCTAssertEqual(selected.screenshot, light.screenshot)
        let status = facts(selected)
        XCTAssertEqual(status["stable"] as? Bool, false)
        XCTAssertNil(status["stableOutsideRegion"])
        XCTAssertEqual(status["automaticReplayAllowed"] as? Bool, false)
        XCTAssertEqual(status["timeoutMs"] as? Double, 1_500)
        XCTAssertEqual(status["elapsedMs"] as? Double, 1_500)
        // Reject stale, partial, and pre-floor samples, even for Home.
        XCTAssertThrowsError(try replayResolutionChanges([nil] + motion, homeChanged: { _ in true }))
        XCTAssertThrowsError(try replayResolutionChanges(Array(recovered.prefix(39)) + [nil, dark, dark],
                                                        homeChanged: { _ in true }))
        XCTAssertThrowsError(try replayResolutionChanges(recovered, floor: 1.49, homeChanged: { _ in true }))
    }

    func testReducedResolutionCannotJoinExteriorEvidenceAcrossTheGap() throws {
        let movie = CGRect(x: 20, y: 80, width: 150, height: 110)
        let frames = try (0..<6).map { index in
            let shade = UInt8(index * 42)
            return try phoneFrame(patches: [(movie, [shade, shade, shade])])
        }
        let region = ScreenRect(movie)
        let baseline = try replayResolutionChanges(frames.map(Optional.some), region: region)
        XCTAssertEqual(facts(baseline)["stableOutsideRegion"] as? Bool, true)
        let interrupted = [frames[0], frames[1], nil, frames[2], frames[3], frames[4]]
        XCTAssertThrowsError(try replayResolutionChanges(interrupted, region: region)) { error in
            XCTAssertEqual((error as? IPhoneUseError)?.code, "post_action_capture_timeout")
        }
        // The old dynamic region could have moved while its pixels were unavailable. All parts of
        // the recovered picture must settle before it regains a positive readiness verdict.
        let recovered = interrupted + [frames[5], frames[5], frames[5], frames[5]]
        let selected = try replayResolutionChanges(recovered, region: region)
        XCTAssertEqual(selected.metadata["previewFrameSequence"] as? Int, 9)
        XCTAssertEqual(facts(selected)["stable"] as? Bool, true)
        XCTAssertNil(facts(selected)["stableOutsideRegion"])
    }

    func testRecoveredWholeWindowStillHonorsTapSelectionFloor() throws {
        let src = try frame()
        let selected = try replayResolutionChanges([src, nil] + Array(repeating: src, count: 10), floor: 0.31)
        XCTAssertEqual(selected.metadata["previewFrameSequence"] as? Int, 8)
        XCTAssertEqual(facts(selected)["stable"] as? Bool, true)
    }

    func testReducedResolutionEventIsNotRetriedByNativeScreenshotPolicies() {
        for policy in [NativePostActionStability.Policy.adjacentTap, .conventional] {
            var count = 0
            XCTAssertThrowsError(try NativePostActionStability.capture(
                policy: policy, checkCancellation: {}, sample: { _ in
                    count += 1
                    guard count == 1 else { throw IPhoneUseError("unexpected_retry", "Native sampler retried") }
                    throw PreviewSampleInterruption.reducedResolution
                })) { error in
                    XCTAssertTrue(error is PreviewSampleInterruption)
                }
            XCTAssertEqual(count, 1)
        }
    }
}

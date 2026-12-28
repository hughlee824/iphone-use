import Foundation
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

extension AXPObservationTests {
    private func temporaryDirectory() throws -> URL {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: path) }
        return path
    }

    func testOneDispatchEvenIfPublicationFails() throws {
        let cache = ObservationCache(directory: try temporaryDirectory())
        var clock = 10.0
        let engine = DeviceExecution(observations: cache, now: { clock })
        let frame = try screenshot()
        _ = try engine.publish(frame)
        var attempts = 0
        _ = try engine.dispatch {
            attempts += 1
            clock += 0.25
            return ["transportStatus": "sent"]
        }
        XCTAssertThrowsError(try engine.observe(afterAction: true) {
            clock += 0.5
            throw IPhoneUseError("capture_failed", "failed")
        })
        XCTAssertThrowsError(try engine.dispatch { attempts += 1; return [:] })
        XCTAssertNil(cache.currentID)
        let latest = try engine.observe { frame }
        XCTAssertEqual(latest.result["observation"] as? String, "o2")
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(engine.timings["dispatch"], 250)
        XCTAssertEqual(engine.timings["perception"], 500)
    }

    func testOnlyAnUndispatchedFailureCanKeepTheSource() throws {
        for uncertain in [true, false] {
            let cache = ObservationCache(directory: try temporaryDirectory())
            let engine = DeviceExecution(observations: cache)
            _ = try engine.publish(screenshot())
            XCTAssertThrowsError(try engine.dispatch {
                throw ActionFailure(code: "interruption", description: "cancelled",
                                    possiblyExecuted: uncertain, requiresObservation: uncertain)
            }) {
                XCTAssertEqual(DeviceExecution.uncertain($0), uncertain)
            }
            XCTAssertEqual(cache.currentID, uncertain ? nil : "o1")
        }
    }

    func testDispatchClassificationDoesNotTurnUnconfirmedInputIntoCompletion() {
        let missingAck = ["code": "native_input_unacknowledged"]
        let sent: [String: Any] = ["transportStatus": "sent"]
        let unknown: [String: Any] = ["ok": false, "outcome": "unknown", "error": missingAck]
        XCTAssertEqual(DeviceDispatch(unknown, facts: sent), .sentUnconfirmed)
        XCTAssertEqual(DeviceDispatch(unknown, facts: [:]), .other)
        XCTAssertEqual(DeviceDispatch(["outcome": "unknown"], facts: sent), .other)
        XCTAssertEqual(DeviceDispatch(["outcome": "not_dispatched", "error": missingAck], facts: sent), .other)
        XCTAssertEqual(DeviceDispatch(["outcome": "completed", "ok": false], facts: sent), .other)
        XCTAssertEqual(DeviceDispatch(["outcome": "completed", "ok": true], facts: [:]), .completed)
    }

    func testExportRequiresAnUnexpiredStableSelection() {
        let descriptor = PreviewFrameDescriptor(firstPacket: 1, completed: 1.02, displayID: 1, nativeWidth: 320,
            nativeHeight: 640, rotation: "rot0", scale: 2, uniqueID: "main", nativeRotation: "rot0",
            pin: UUID(), sequence: 10)
        func eligible(_ stable: Bool, now: Double) -> Bool {
            PreviewTapSelection(sample: descriptor, stability: ["stable": stable, "frameHash": "bytes"],
                                 completed: [1.02], decision: 1.04).canExportDirectly(now: now)
        }
        XCTAssertTrue(eligible(true, now: 1.05))
        XCTAssertFalse(eligible(true, now: 1.01))
        XCTAssertFalse(eligible(true, now: 1.14))
        XCTAssertFalse(eligible(false, now: 1.05))
    }

    func testOnlyUnresolvedReadingMotionDefersTheTreeUntilAnotherSample() {
        let descriptor = PreviewFrameDescriptor(firstPacket: 1, completed: 1.02, displayID: 1, nativeWidth: 320,
            nativeHeight: 640, rotation: "rot0", scale: 2, uniqueID: "main", nativeRotation: "rot0",
            pin: UUID(), sequence: 10)
        func refresh(_ demand: AXDemand, _ reason: String = "dynamic_or_transitioning",
                     stable: Bool = false, scoped: Bool = false) -> Bool {
            let facts: [String: Any] = ["stable": stable, "reason": reason, "stableOutsideRegion": scoped]
            return PreviewTapSelection(sample: descriptor, stability: facts, completed: [1.02], decision: 1.04)
                .needsReadingRecovery(for: demand)
        }
        XCTAssertTrue(refresh(.reading))
        XCTAssertFalse(refresh(.reading, scoped: true))
        XCTAssertFalse(refresh(.reading, stable: true))
        XCTAssertFalse(refresh(.reading, "insufficient_capture_evidence"))
        XCTAssertFalse(refresh(.receipt))
        XCTAssertFalse(refresh(.full))
    }

    func testReconnectReplacesOnlyTheImageAndNeverReusesAConsumedPin() throws {
        var count = 0
        let reply = payload().merging(["axReadDiagnostics": ["reconnect": ["outcome": "succeeded"]]]) { $1 }
        func image() throws -> CapturedObservation {
            count += 1
            let frame = try screenshot()
            return CapturedObservation(nodes: [], metadata: frame.metadata.merging(["read": count]) { $1 },
                                       screenshot: frame.screenshot)
        }
        let combined = try AXPObservation.capture(device: "device", generation: "generation",
            read: { _ in reply }, screenshot: image, checkCancellation: {})
        XCTAssertEqual(count, 2)
        XCTAssertEqual(combined.metadata["read"] as? Int, 2)
        XCTAssertEqual(combined.metadata["axStatus"] as? String, "available")
        XCTAssertThrowsError(try AXPObservation.captureParallelSelected(device: "device", generation: "generation",
            read: { _ in reply }, export: image, checkCancellation: {}))
        XCTAssertEqual(count, 3)
        let fresh = try AXPObservation.captureSelected(image(), device: "device", generation: "generation",
            refresh: image, read: { reply }, checkCancellation: {})
        XCTAssertEqual(fresh.metadata["read"] as? Int, 5)
    }
}

extension NativePostActionStabilityTests {
    func testLaunchUsesOnlyAPostAcknowledgementPairAndPreservesTheFallback() throws {
        typealias Policy = NativePostActionStability.Policy
        XCTAssertEqual(Policy.native(for: "home", adaptive: true), .conventional)
        XCTAssertEqual(Policy.native(for: nil, adaptive: true), .conventional)
        XCTAssertEqual(Policy.native(for: "open", adaptive: false), .conventional)
        XCTAssertEqual(Policy.native(for: "tap", adaptive: false), .adjacentTap)
        let policy = Policy.native(for: "open", adaptive: true)
        XCTAssertEqual(policy, .adjacentLaunch)
        let picture = try frame(88)
        var time = 0.0
        let result = try NativePostActionStability.capture(policy: policy, now: { time },
            pause: { _ in XCTFail("No serial sleep") }, checkCancellation: {}, sample: { _ in
                time += 0.13
                return picture
            })
        XCTAssertGreaterThanOrEqual(time, 0.4)
        XCTAssertLessThan(time, 1.5)
        XCTAssertEqual(facts(result)["stable"] as? Bool, true)
    }

    func testNativeScrollRequiresAQuietPairAfterTheInitialMotion() throws {
        var time = 0.0
        let first = try frame(10)
        let second = try frame(220)
        let result = try NativePostActionStability.capture(policy: .adjacentScroll, now: { time },
            pause: { _ in XCTFail("No blocking settle sleep") }, checkCancellation: {}, sample: { _ in
                time += 0.11
                return time < 0.25 ? first : second
            })
        XCTAssertTrue(try XCTUnwrap(facts(result)["stable"] as? Bool))
        XCTAssertEqual(result.screenshot, second.screenshot)
        XCTAssertGreaterThanOrEqual(time, 0.44)
    }
}

extension NativePostActionStabilityTests {
    func testLaunchAndScrollMayFinishAnInFlightPairButNeverStartAThirdSampleLate() throws {
        let first = try frame(), changed = try frame(10)
        for policy in [NativePostActionStability.Policy.adjacentLaunch, .adjacentScroll] {
            for (last, returned, ready) in [(first, 1.85, true), (changed, 1.85, false), (first, 2.11, false)] {
                var time = 0.0, count = 0
                let result = try NativePostActionStability.capture(
                    policy: policy, now: { time }, checkCancellation: {}, sample: { cutoff in
                        XCTAssertEqual(cutoff, 1.5)
                        XCTAssertLessThan(time, cutoff)
                        count += 1
                        guard count <= 2 else { throw IPhoneUseError("late_sample", "Unexpected sample") }
                        time = count == 1 ? 1.31 : returned
                        return count == 1 ? first : last
                    })
                XCTAssertEqual(count, 2)
                XCTAssertEqual(facts(result)["stable"] as? Bool, ready)
                XCTAssertEqual(facts(result)["timeoutMs"] as? Double, 2100)
            }
        }
    }

    func testOnlyReadingWithLiveVideoCanFollowInertiaBeyondTheInitialWindow() throws {
        let image = try frame()
        for reading in [false, true] {
            var index = 0, clock = 0.0
            let result = try NativePostActionStability.capture(
                policy: .previewWindow, previewGeneration: "preview", reading: reading, now: { clock },
                checkCancellation: {}, sample: { deadline in
                    XCTAssertEqual(deadline, reading && index > 0 ? 2.1 : 1.5)
                    guard index < 5 else { throw IPhoneUseError("late_sample", "Unexpected sample") }
                    index += 1
                    let decoded = 1.42 + Double(index) * 0.04
                    clock = decoded + 0.001
                    var metadata = image.metadata
                    metadata["captureSource"] = "preview_decoded_frame"
                    metadata["previewGeneration"] = "preview"
                    metadata["previewFrameSequence"] = index
                    metadata["previewFrameCompletedUptime"] = decoded
                    return CapturedObservation(nodes: [], metadata: metadata, screenshot: image.screenshot)
                })
            XCTAssertEqual(index, reading ? 4 : 2)
            XCTAssertEqual(facts(result)["stable"] as? Bool, reading)
        }
    }
}

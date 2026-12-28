import Foundation
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

final class PreviewActionAdmissionTests: XCTestCase {
    let screen = screenTestContext()
    let video = ScreenRect(CGRect(x: 30, y: 40, width: 140, height: 90))
    let button = CGPoint(x: 240, y: 300)

    func request(_ kind: PreviewActionKind, start: Double? = 4.7, end: CGPoint? = nil,
                 ignoring: ScreenRect? = nil) throws -> PreviewTapRequest {
        let check: [String: Any] = ["captureSource": "instruments_screenshot",
                                    "stage": "before_input", "screenGuard": ["accepted": true],
                                    "inTime": true]
        var facts: [String: Any] = ["hostCompletedUptime": 5.0, "contactReleaseQueued": true, "preInputChecks": [check]]
        facts["hostStartedUptime"] = start
        let bounds = CoordinateGesture.actionRegions(start: button, end: end, screen: screen.screen.cgRect)
        return try XCTUnwrap(PreviewTapRequest(actionResult: facts, rotation: "rot0", context: screen,
                                               ignoring: ignoring, kind: kind, protectedBounds: bounds))
    }

    private func unexpectedRead(_ time: Double) -> ScreenRect? {
        XCTFail("Unexpected history read at \(time)")
        return nil
    }

    func testTapFloorIsIndependentOfGuardSourceAndCaptureLatency() throws {
        var check: [String: Any] = ["stage": "before_input", "screenGuard": ["accepted": true], "inTime": true]
        func make(_ kind: PreviewActionKind) -> PreviewTapRequest? {
            PreviewTapRequest(actionResult: ["hostCompletedUptime": 5.0, "contactReleaseQueued": true,
                                             "preInputChecks": [check]], rotation: "rot0", context: screen,
                              ignoring: nil, kind: kind)
        }
        XCTAssertNil(make(.tap))
        check["captureSource"] = "unknown"
        XCTAssertNil(make(.tap))
        for source in ["preview_decoded_frame", "coredevice_screenshot", "instruments_screenshot"] {
            check["captureSource"] = source
            XCTAssertNil(make(.keyboard))
            for latency: Double? in [nil, 45, 850] {
                check["captureTimingsMs"] = latency.map { ["total": $0] }
                XCTAssertEqual(try XCTUnwrap(make(.tap)).earliestFirstPacket, 5.4, accuracy: 0.000_001)
                XCTAssertEqual(try XCTUnwrap(make(.swipe)).earliestFirstPacket, 5.0)
            }
        }
        check["screenGuard"] = ["accepted": false]
        XCTAssertNil(make(.tap))
        XCTAssertNil(make(.swipe))
    }

    func testDelegatedNavigationKeepsTransitionFloorAndSparseFrameBudget() throws {
        var receipt = try request(.tap)
        let threshold = receipt.earliestFirstPacket
        XCTAssertEqual(receipt.candidateDeadline(started: 5, cutoff: 6.5, hasFrame: false), 6.5)
        receipt.navigationReceipt = true
        let copy = try JSONDecoder().decode(PreviewTapRequest.self, from: JSONEncoder().encode(receipt))
        XCTAssertTrue(copy.validFloor)
        XCTAssertEqual(copy.earliestFirstPacket, threshold)
        XCTAssertEqual(copy.candidateDeadline(started: 5, cutoff: 6.5, hasFrame: false), 5.9)
        XCTAssertEqual(copy.candidateDeadline(started: 5, cutoff: 5.65, hasFrame: false), 5.65)
        XCTAssertEqual(copy.candidateDeadline(started: 5, cutoff: 6.5, hasFrame: true), 6.5)
        for few in [[5.41, 5.42, 5.43], [5.41, 5.65], [5.2, 5.49, 5.68]] {
            XCTAssertEqual(copy.candidateDeadline(started: 5, cutoff: 6.5, hasFrame: true, times: few), 6.5)
        }
        let moving = [5.41, 5.48, 5.56]
        XCTAssertEqual(copy.candidateDeadline(started: 5, cutoff: 6.5, hasFrame: true, times: moving), 5.9)
        let early = [5.015, 5.04, 5.32, 5.38]
        XCTAssertEqual(copy.candidateDeadline(started: 5, cutoff: 6.5, hasFrame: true, times: early + moving), 5.9)
        for short in [[5.42, 5.67], [5.41, 5.43, 5.44]] {
            XCTAssertEqual(copy.candidateDeadline(started: 5, cutoff: 6.5, hasFrame: true, times: early + short), 6.5)
        }
        let ordinary = try request(.tap)
        XCTAssertEqual(ordinary.candidateDeadline(started: 5, cutoff: 6.5, hasFrame: true, times: moving), 6.5)
        for var bad in try [request(.swipe), request(.tap, ignoring: video), request(.longPress)] {
            bad.navigationReceipt = true
            XCTAssertFalse(bad.validFloor)
            XCTAssertEqual(bad.candidateDeadline(started: 5, cutoff: 6.5, hasFrame: true, times: moving), 6.5)
            XCTAssertEqual(bad.candidateDeadline(started: 5, cutoff: 6.5, hasFrame: false), 6.5)
        }
    }

    func testSparseSearchPreviewCanSwitchToNativeWithoutShorteningOrdinaryKeyboardSampling() throws {
        var binding = PreviewObservationBinding(identity: ("phone", "session"), previewGeneration: "preview",
                                                geometry: "geometry", lease: "lease")
        binding.context = screen
        binding.rotation = "rot0"
        var request = try XCTUnwrap(PreviewTapRequest(keyboardAt: 5, binding: binding, ignoring: nil))
        XCTAssertEqual(request.candidateDeadline(started: 5, cutoff: 6.5, hasFrame: false), 6.5)
        XCTAssertEqual(request.candidateDeadline(started: 5, cutoff: 6.5, hasFrame: true), 6.5)
        request.searchReceipt = true
        let copy = try JSONDecoder().decode(PreviewTapRequest.self, from: JSONEncoder().encode(request))
        XCTAssertEqual(copy.candidateDeadline(started: 5, cutoff: 6.5, hasFrame: false), 5.9)
        XCTAssertEqual(copy.candidateDeadline(started: 5, cutoff: 6.5, hasFrame: true), 5.9)
        XCTAssertEqual(copy.candidateDeadline(started: 5, cutoff: 5.7, hasFrame: false), 5.7)
    }

    func testKeyboardWindowRequiresCurrentDisplayAndRegistrationTime() throws {
        var binding = PreviewObservationBinding(identity: ("phone", "session"), previewGeneration: "preview",
                                                geometry: "geometry", lease: "lease")
        func make(_ time: Double) -> PreviewTapRequest? {
            PreviewTapRequest(keyboardAt: time, binding: binding, ignoring: video)
        }
        XCTAssertNil(make(5))
        binding.context = screenTestContext(orientation: -1)
        binding.rotation = "rot0"
        XCTAssertNil(make(5))
        binding.context = screen
        binding.rotation = "unknown"
        XCTAssertNil(make(5))
        binding.rotation = "rot0"
        for start in [Double.nan, .infinity, 0, -1] { XCTAssertNil(make(start)) }
        let rotated = screenTestContext(orientation: 4)
        let changed = PreviewTapRequest(keyboardAt: 5, binding: binding, ignoring: video, sourceContext: rotated)
        XCTAssertNil(try XCTUnwrap(changed).ignoring)
        let encoded = try JSONEncoder().encode(XCTUnwrap(make(5)))
        let request = try JSONDecoder().decode(PreviewTapRequest.self, from: encoded)
        XCTAssertEqual(request.kind, .keyboard)
        XCTAssertEqual(request.release, 5)
        XCTAssertEqual(request.earliestFirstPacket, 5)
        XCTAssertTrue(request.validFloor)
        XCTAssertEqual(request.ignoring, video)
        XCTAssertNil(request.motionBaselineBefore)
        XCTAssertNil(request.protectedBounds)
        XCTAssertNil(request.regionForObservation(lookup: unexpectedRead))
        var altered = try jsonObject(encoded)
        altered["earliestFirstPacket"] = 5.4
        XCTAssertFalse(try JSONDecoder().decode(PreviewTapRequest.self, from: jsonData(altered)).validFloor)
    }

    func testCaptureRejectsAlteredTapAndSwipeFloors() throws {
        for kind: PreviewActionKind in [.tap, .swipe, .longPress, .doubleTap, .pinch] {
            let original = try request(kind)
            var payload = try jsonObject(JSONEncoder().encode(original))
            for candidate in [original.earliestFirstPacket.nextDown, original.earliestFirstPacket.nextUp] {
                payload["earliestFirstPacket"] = candidate
                let decoded = try JSONDecoder().decode(PreviewTapRequest.self, from: jsonData(payload))
                XCTAssertFalse(decoded.validFloor)
            }
        }
    }

    func testSharesWindowButPreservesGestureFloorAndFreezesBeforeContact() throws {
        for kind: PreviewActionKind in [.tap, .swipe, .longPress, .doubleTap, .pinch] {
            let original = try request(kind)
            let decoded = try JSONDecoder().decode(PreviewTapRequest.self, from: JSONEncoder().encode(original))
            XCTAssertEqual(decoded.kind, kind)
            XCTAssertTrue(decoded.validFloor)
            let floor = [PreviewActionKind.tap, .doubleTap, .longPress].contains(kind) ? 5.4 : 5.0
            XCTAssertEqual(decoded.earliestFirstPacket, floor, accuracy: 0.000001)
            XCTAssertEqual(decoded.regionForObservation { time in
                XCTAssertEqual(time, 4.7)
                return video
            }, video)
        }
        XCTAssertNil(try request(.tap, start: 5.1).regionForObservation(lookup: unexpectedRead))
        XCTAssertNil(try request(.swipe, start: nil).regionForObservation(lookup: unexpectedRead))
        XCTAssertEqual(PreviewActionKind(rawValue: "double-tap"), .doubleTap)
        XCTAssertEqual(PreviewActionKind(rawValue: "long-press"), .longPress)
        XCTAssertNil(PreviewActionKind(rawValue: "type"))
    }

    func testUncertainOrMissingReleaseCannotEnterPreviewSelection() {
        let check: [String: Any] = ["captureSource": "preview_decoded_frame", "stage": "before_input",
                                    "screenGuard": ["accepted": true], "inTime": true]
        for kind: PreviewActionKind in [.tap, .swipe, .longPress, .doubleTap, .pinch] {
            var facts: [String: Any] = ["hostCompletedUptime": 5.0, "contactReleaseQueued": true,
                                        "preInputChecks": [check], "transportStatus": "uncertain"]
            XCTAssertNil(PreviewTapRequest(actionResult: facts, rotation: "rot0",
                                          context: screen, ignoring: nil, kind: kind))
            facts["transportStatus"] = "sent"
            facts["contactReleaseQueued"] = false
            XCTAssertNil(PreviewTapRequest(actionResult: facts, rotation: "rot0",
                                          context: screen, ignoring: nil, kind: kind))
        }
    }

    func testLearnedRegionCannotCoverGuardedTargetOrSwipePathOrCombineWithManualExclusion() throws {
        XCTAssertNil(try request(.swipe, end: CGPoint(x: 60, y: 50)).regionForObservation { _ in video })
        let adjacent = ScreenRect(CGRect(x: button.x - 20, y: button.y - 5, width: 10, height: 10))
        XCTAssertNil(try request(.tap).regionForObservation { _ in adjacent })
        XCTAssertNil(try request(.tap, ignoring: video).regionForObservation(lookup: unexpectedRead))
        XCTAssertNil(try request(.swipe).regionForObservation { _ in nil })
    }
}

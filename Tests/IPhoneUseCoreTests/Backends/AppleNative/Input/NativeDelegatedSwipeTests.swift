import Foundation
import XCTest
@testable import IPhoneUseCore

final class NativeDelegatedSwipeTests: XCTestCase {
    private func budget() -> NativeCaptureBudget {
        NativeCaptureBudget(requestDeadline: ProcessInfo.processInfo.systemUptime + 2)
    }

    func testNativeSwipeUsesDisplayStateWithoutCapturingAndRetainsPostActionPreview() throws {
        for source in ["instruments_screenshot", "coredevice_screenshot"] {
            let frames = try NativeInputFrames(source: source) { XCTFail("Unrelated preview"); return nil }
            var checks = 0
            let metadata = ["captureSource": source]
            let result = try frames.gestureDisplay(metadata, kind: "swipe", budget: budget()) { phase in
                XCTAssertEqual(phase.validationSource, "swipe_display")
                checks += 1
            }
            XCTAssertEqual(checks, 1)
            XCTAssertEqual(result["validationScope"] as? String, "native_swipe_display")
            XCTAssertEqual(result["pixelComparison"] as? Bool, false)
            XCTAssertNil(result["screenChange"])
            XCTAssertNil(result["regionChanges"])
            let stage: [String: Any] = ["stage": "before_input", "captureSource": source, "inTime": true,
                                        "screenGuard": result]
            var receipt: [String: Any] = ["transportStatus": "sent", "contactReleaseQueued": true,
                                          "hostCompletedUptime": 2.0, "preInputChecks": [stage]]
            func request() -> PreviewTapRequest? {
                PreviewTapRequest(actionResult: receipt, rotation: "rot0", context: screenTestContext(),
                                  ignoring: nil, kind: .swipe, reading: true)
            }
            XCTAssertTrue(request()?.reading == true)
            receipt["contactReleaseQueued"] = false
            XCTAssertNil(request())
            XCTAssertThrowsError(try frames.gestureDisplay([:], kind: "swipe", budget: budget()) { _ in
                throw NativeInputFrames.stale
            })
            XCTAssertEqual(frames.reads.attempts, 0)
        }
    }

    func testDelegatedGesturesBindLiveOwnerAndGeometryWithoutRequiringIdenticalFrames() throws {
        let source: [String: Any] = [
            "deviceID": "device", "sessionGeneration": "session", "captureSource": "preview_decoded_frame",
            "previewGeneration": "stream", "previewGuardLease": "owner", "previewObservationGeometry": "shape"
        ]
        var display = true, reads = 0
        let frames = try NativeInputFrames(source: "preview_decoded_frame") {
            .init(read: { _ in XCTFail("No pre-swipe frame"); throw NativeInputFrames.stale },
                  verify: { _, _ in XCTFail("No image verification") },
                  observationBinding: { _ in
                      reads += 1
                      return PreviewObservationBinding(identity: ("device", "session"), previewGeneration: "stream",
                                                       geometry: "shape", lease: "owner")
                  }, checkDisplay: { _ in if !display { throw NativeInputFrames.stale } })
        }
        for kind in ["tap", "swipe"] {
            func check(_ meta: [String: Any]) throws {
                let result = try frames.gestureDisplay(meta, kind: kind, budget: budget()) { _ in
                    XCTFail("Cannot change capture source")
                }
                XCTAssertEqual(result["validationScope"] as? String, "native_\(kind)_display")
                XCTAssertEqual(result["pixelComparison"] as? Bool, false)
            }
            display = true
            try check(source)
            try check(source.merging(["frameHash": "new", "previewFrameSequence": 500]) { $1 })
            for key in source.keys {
                XCTAssertThrowsError(try check(source.merging([key: "different"]) { $1 })) {
                    XCTAssertEqual(($0 as? ActionFailure)?.possiblyExecuted, false)
                }
            }
            display = false
            XCTAssertThrowsError(try check(source))
        }
        XCTAssertEqual(reads, (source.count + 2) * 2)
        XCTAssertEqual(frames.reads.attempts, 0)
    }
}

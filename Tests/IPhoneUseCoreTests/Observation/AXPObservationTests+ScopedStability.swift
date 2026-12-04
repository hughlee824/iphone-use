import XCTest
@testable import IPhoneUseCore

extension AXPObservationTests {
    func testRefreshPreservesOnlyEvidenceValidForItsFrameAndKeepsHistoricalRegion() throws {
        let region = ["x": 12, "y": 20, "width": 60, "height": 40]
        let sampled: [String: Any] = ["stable": false, "stableOutsideRegion": true,
            "reason": "stable_outside_dynamic_region", "dynamicRegionPoints": region,
            "automaticReplayAllowed": false, "samples": 12, "frameHash": "selected"]
        let inside = ["x": 15, "y": 30, "width": 4, "height": 6]
        let crossing = ["x": 70, "y": 30, "width": 4, "height": 6]
        let cases: [([String: Any], Bool)] = [
            (["status": "unchanged"], true), (["status": "changed", "changedBoundsPoints": inside], true),
            (["status": "changed", "changedBoundsPoints": crossing], false), (["status": "changed"], false),
            (["status": "context_mismatch"], false), (["status": "dimensions_mismatch"], false)
        ]
        for (change, applies) in cases {
            let result = AXPObservation.revalidated(sampled, change: change, frameHash: "returned")
            let capture = CapturedObservation(nodes: [], metadata: ["postActionStability": result], screenshot: Data())
            let receipt = try XCTUnwrap(capture.stabilityReceipt)
            let earlier = try XCTUnwrap(receipt["beforeAX"] as? [String: Any])
            XCTAssertEqual(earlier["dynamicRegionPoints"] as? [String: Int], region)
            XCTAssertEqual(earlier["stableOutsideRegion"] as? Bool, true)
            XCTAssertNil(earlier["samples"])
            XCTAssertEqual(receipt["stable"] as? Bool, false)
            XCTAssertEqual(receipt["dynamicRegionPoints"] as? [String: Int], applies ? region : nil)
            let reason = applies ? "stable_outside_dynamic_region" : "changed_during_ax_capture"
            XCTAssertEqual(receipt["reason"] as? String, reason)
            XCTAssertEqual(receipt["automaticReplayAllowed"] as? Bool, false)
            let text = StandardCompactAX.stabilityEvidence(receipt).joined(separator: " ")
            XCTAssertTrue(text.contains("stable_before_ax=false"))
            XCTAssertTrue(text.contains("stable_outside_before_ax_pt=12,20,60,40"))
        }
    }

    func testMissingPreviewEvidenceAndSuccessfulNativeFallbackAreDistinguishable() throws {
        let base = try screenshot()
        let insufficient: [String: Any] = ["stable": false, "reason": "insufficient_capture_evidence"]
        let changed = AXPObservation.revalidated(insufficient, change: ["status": "changed"], frameHash: "new")
        var metadata = base.metadata
        metadata["postActionStability"] = changed
        let frame = CapturedObservation(nodes: [], metadata: metadata, screenshot: base.screenshot)
        XCTAssertTrue(StandardCompactAX.stabilityEvidence(try XCTUnwrap(frame.stabilityReceipt))
            .contains("preview_evidence=insufficient"))
        metadata["previewTap"] = ["fallback": true, "reason": "preview_unavailable"]
        metadata["postActionStability"] = ["stable": true, "reason": "stable"]
        let fallback = CapturedObservation(nodes: [], metadata: metadata, screenshot: base.screenshot)
        let receipt = try XCTUnwrap(fallback.stabilityReceipt)
        XCTAssertEqual(receipt["stable"] as? Bool, true)
        XCTAssertEqual(receipt["previewFallback"] as? Bool, true)
        XCTAssertEqual(StandardCompactAX.stabilityEvidence(receipt), ["preview_fallback=native"])
    }
}

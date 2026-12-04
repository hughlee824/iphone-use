import Foundation
import XCTest
@testable import IPhoneUseCore

extension AXPObservationTests {
    private func facts(_ image: CapturedObservation) throws -> [String: Any] {
        try XCTUnwrap(image.metadata["standalonePreview"] as? [String: Any])
    }

    func testStandaloneColdObservationDoesNotReadOrWaitForPreview() throws {
        var nativeReads = 0
        let result = try NativeStandaloneObservation.capture(bind: { nil as String? }, preview: { _ in
            XCTFail("Cold path touched preview"); throw PreviewSampleClient.unavailable
        }, native: {
            nativeReads += 1; return try self.screenshot()
        }, checkCancellation: {}, invalidate: { XCTFail("Cold path changed media ownership") })
        XCTAssertEqual(nativeReads, 1)
        XCTAssertEqual(try facts(result)["attempted"] as? Bool, false)
        XCTAssertEqual(try facts(result)["fallback"] as? Bool, false)
    }

    func testStandalonePreviewReportsOwnershipAndKeepsFreshAXAndPixels() throws {
        let result = try NativeStandaloneObservation.capture(bind: { "live" }, preview: { generation in
            let image = try self.screenshot()
            var metadata = image.metadata
            metadata["previewGeneration"] = generation
            let fresh = CapturedObservation(nodes: [], metadata: metadata, screenshot: image.screenshot)
            return try AXPObservation.capture(device: "device", generation: "generation",
                read: { _ in self.payload() }, screenshot: { fresh }, checkCancellation: {})
        }, native: { XCTFail("Unexpected native capture"); throw PreviewSampleClient.unavailable },
           checkCancellation: {}, invalidate: { XCTFail("Healthy preview invalidated") })
        XCTAssertEqual(result.metadata["axStatus"] as? String, "available")
        XCTAssertFalse(result.nodes.isEmpty)
        XCTAssertEqual(try facts(result)["verifiedPreviewGenerationAfterAX"] as? String, "live")
        XCTAssertEqual(try facts(result)["fallback"] as? Bool, false)
    }

    func testStandaloneBindOrPublishFailureBeginsAnIndependentNativeObservation() throws {
        for failAtBind in [false, true] {
            var invalidations = 0, nativeReads = 0, previewReads = 0
            let result = try NativeStandaloneObservation.capture(bind: { () throws -> String? in
                if failAtBind { throw PreviewSampleClient.unavailable }
                return "old-binding"
            }, preview: { _ in
                previewReads += 1
                throw PreviewSampleClient.unavailable
            }, native: {
                nativeReads += 1
                return CapturedObservation(nodes: [], metadata: ["testSource": "new-native"], screenshot: Data([2]))
            }, checkCancellation: {}, invalidate: { invalidations += 1 })
            XCTAssertEqual(nativeReads, 1)
            XCTAssertEqual(previewReads, failAtBind ? 0 : 1)
            XCTAssertEqual(invalidations, 1)
            XCTAssertEqual(result.screenshot, Data([2]))
            XCTAssertEqual(result.metadata["testSource"] as? String, "new-native")
            XCTAssertEqual(try facts(result)["fallback"] as? Bool, true)
            XCTAssertEqual(try facts(result)["reason"] as? String, "preview_unavailable")
            XCTAssertNil(try facts(result)["verifiedPreviewGenerationAfterAX"])
        }
    }

    func testCancelledStandalonePreviewDoesNotStartANativeFallback() {
        var cancelled = false
        XCTAssertThrowsError(try NativeStandaloneObservation.capture(bind: { "current" }, preview: { _ in
            cancelled = true; throw PreviewSampleClient.unavailable
        }, native: { XCTFail("Cancelled capture started a native read"); throw PreviewSampleClient.unavailable },
           checkCancellation: {
               if cancelled { throw IPhoneUseError("native_cancelled", "Cancelled") }
           }, invalidate: { XCTFail("Cancellation should not rebind media") })) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "native_cancelled")
        }
    }
}

import Foundation
import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

extension AXPObservationTests {
    func testUnreadablePushCountIsDiagnosticOnly() throws {
        var value = payload()
        value["pushCache"] = ["notifications": 8, "parsed": 2, "decodeFailures": 3, "unknown": 12, "reused": -1]
        let snapshot = try AXPSnapshot.decode(value, device: "device")
        XCTAssertEqual(snapshot.collection["pushCache"] as? [String: Int],
                       ["notifications": 8, "parsed": 2, "decodeFailures": 3])
        XCTAssertEqual(snapshot.nodes.count, 3)
    }

    func testRecoveredReadKeepsEvidenceSeparateFromSnapshotValidation() throws {
        let image = try screenshot()
        let diagnostics: [String: Any] = [
            "firstFailure": ["stage": "ax.frontmost_before", "reason": "semantic_reply_timeout", "elapsedMs": 4000],
            "reconnect": ["outcome": "succeeded", "elapsedMs": 500]
        ]
        for stale in [false, true] {
            var value = payload()
            value["axReadDiagnostics"] = diagnostics
            if stale { value["startedAt"] = Date().timeIntervalSince1970 - 60 }
            let result = try AXPObservation.capture(
                device: "device", generation: "generation", read: { _ in value },
                screenshot: { image }, checkCancellation: {})
            XCTAssertEqual(result.metadata["axReadDiagnostics"] as? NSDictionary, diagnostics as NSDictionary)
            XCTAssertEqual(result.metadata["axStatus"] as? String, stale ? "unavailable" : "available")
            XCTAssertEqual(result.metadata["axErrorCode"] as? String, stale ? "axp_context_changed" : nil)
            XCTAssertEqual(result.nodes.isEmpty, stale)
        }
    }

    func testSingleScreenshotHasRequestTimingWithoutInventedComparison() throws {
        let image = try screenshot()
        var captures = 0
        let result = try AXPObservation.capture(
            device: "device", generation: "generation", read: { _ in self.payload() },
            screenshot: { captures += 1; return image }, checkCancellation: {})
        XCTAssertEqual(captures, 1)
        XCTAssertEqual(result.nodes.count, 3)
        XCTAssertNil(result.metadata["axReadDiagnostics"])
        XCTAssertEqual(result.screenshot, image.screenshot)
        XCTAssertNil(result.axComparisonScreenshot)
        XCTAssertNil(result.metadata["axScreenComparison"])
        XCTAssertNil(result.metadata["axScreenConsistent"])
        let timing = try XCTUnwrap(result.metadata["observationAcquisition"] as? [String: Any])
        XCTAssertEqual(timing["strategy"] as? String, "parallel_ax_screenshot")
        XCTAssertEqual(timing["atomic"] as? Bool, false)
        XCTAssertEqual(timing["clock"] as? String, "host_unix_seconds")
        for key in ["ax", "screenshot"] {
            let interval = try XCTUnwrap(timing[key] as? [String: Double])
            XCTAssertLessThanOrEqual(try XCTUnwrap(interval["startedAt"]), try XCTUnwrap(interval["finishedAt"]))
        }
    }

    func testContextDiagnosticsRetainMissingVersusNullAndImageShortCircuit() throws {
        let initial = try screenshot()
        var metadata = initial.metadata
        metadata.removeValue(forKey: "displayUniqueID")
        metadata["sessionGeneration"] = "replacement"
        let changed = CapturedObservation(nodes: [], metadata: metadata, screenshot: Data())
        let comparison = try AXPScreenComparison(initial, changed)
        XCTAssertFalse(comparison.equivalent)
        XCTAssertEqual(comparison.result["contextMismatchKeys"] as? [String], ["sessionGeneration", "displayUniqueID"])
        XCTAssertEqual(comparison.result["afterMissingContextKeys"] as? [String], ["displayUniqueID"])
        XCTAssertEqual(comparison.result["pixelComparisonPerformed"] as? Bool, false)
        XCTAssertNil(comparison.result["pixelComparison"])
        XCTAssertEqual(comparison.frameChange["status"] as? String, "context_mismatch")
        XCTAssertNil(comparison.frameChange["changedPixels"])
        metadata = initial.metadata; metadata["displayUniqueID"] = NSNull()
        let nullDisplay = CapturedObservation(nodes: [], metadata: metadata, screenshot: initial.screenshot)
        XCTAssertTrue(try AXPScreenComparison(nullDisplay, nullDisplay).equivalent)
        XCTAssertThrowsError(try AXPScreenComparison(
            initial, CapturedObservation(nodes: [], metadata: initial.metadata, screenshot: Data())))
    }

    func testUnchangedAXPairPreservesEarlierTimeoutAndDoesNotInventMotionForDifferentSizes() throws {
        let base = try screenshot()
        var metadata = base.metadata
        metadata["postActionStability"] = ["stable": false, "reason": "insufficient_stable_samples"]
        let previous = CapturedObservation(nodes: [], metadata: metadata, screenshot: base.screenshot)
        let observation = try AXPObservation.capture(device: "device", generation: "generation", previous: previous,
            read: { _ in self.payload() }, screenshot: { base }, checkCancellation: {})
        let facts = try XCTUnwrap(observation.metadata["postActionStability"] as? [String: Any])
        let before = try XCTUnwrap(facts["beforeAX"] as? [String: Any])
        XCTAssertEqual(before["reason"] as? String, "insufficient_stable_samples")
        XCTAssertEqual(facts["stable"] as? Bool, false)
        let change = try XCTUnwrap(facts["axFrameChange"] as? [String: Any])
        XCTAssertEqual(change["status"] as? String, "unchanged")
        XCTAssertEqual(change["changedPixels"] as? Int, 0)
        XCTAssertNil(change["changedBoundsPoints"])
        let resized = CapturedObservation(nodes: [], metadata: base.metadata, screenshot: try screenPNG(width: 195))
        let incomparable = try AXPScreenComparison(base, resized).frameChange
        XCTAssertEqual(incomparable["status"] as? String, "dimensions_mismatch")
        XCTAssertNil(incomparable["changedPixels"])
    }

    func testFailureAndStaleSnapshotKeepTimingAndRemainDistinct() throws {
        let image = try screenshot()
        let failed = try AXPObservation.capture(
            device: "device", generation: "generation", read: { _ in throw IPhoneUseError("timeout", "fixture") },
            screenshot: { image }, checkCancellation: {})
        XCTAssertNotNil(failed.metadata["observationAcquisition"])
        XCTAssertEqual(failed.metadata["axErrorCode"] as? String, "timeout")
        var old = payload(); old["startedAt"] = Date().timeIntervalSince1970 - 60
        let stale = try AXPObservation.capture(
            device: "device", generation: "generation", read: { _ in old },
            screenshot: { image }, checkCancellation: {})
        XCTAssertNotNil(stale.metadata["observationAcquisition"])
        XCTAssertEqual(stale.metadata["axErrorCode"] as? String, "axp_context_changed")
    }

    func testLegacyComparisonEvidenceFollowsCacheLifetimeAndExplicitArchive() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let initial = try screenshot()
        var capture = try AXPObservation.capture(
            device: "device", generation: "generation", read: { _ in self.payload() },
            screenshot: { initial }, checkCancellation: {})
        capture.axComparisonScreenshot = initial.screenshot // Legacy/explicit evidence, not normal capture.
        let cache = ObservationCache(directory: root)
        let response = try cache.store(capture)
        let path = try XCTUnwrap(response["axComparisonScreenshot"] as? String)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), initial.screenshot)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int, 0o600)
        let inspected = try cache.inspect(ObservationReference("o1"), offset: 0)
        XCTAssertEqual(inspected["axComparisonScreenshot"] as? String, path)
        let archived = EvidenceArchive.render(
            ["ok": true, "result": response], directory: root.appendingPathComponent("archive"))
        XCTAssertNil(archived["archiveErrors"])
        let saved = try XCTUnwrap((archived["artifacts"] as? [String: String])?["axComparisonScreenshot"])
        XCTAssertNil(try cache.store(initial)["axComparisonScreenshot"])
        _ = try cache.store(capture)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        try cache.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.directory.path))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: saved)), initial.screenshot)
    }
}

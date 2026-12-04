import Foundation
import IPhoneUseRunnerSupport

// Pixel differences are evidence, not an AX association veto or action authority.
struct AXPScreenComparison {
    let equivalent: Bool
    let contextCompatible: Bool
    let result: [String: Any]
    let frameChange: [String: Any]

    init(_ first: CapturedObservation, _ second: CapturedObservation) throws {
        let contextKeys = ["deviceID", "sessionGeneration", "displayID", "displayUniqueID",
                           "displayRotation", "screenFrame"]
        let differences = contextKeys.filter { key in
            guard let left = first.metadata[key], let right = second.metadata[key] else { return true }
            return !NSDictionary(dictionary: [key: left]).isEqual(to: [key: right])
        }
        let keys = contextKeys + ["captureStartedAt", "captureCompletedAt", "screenshotCapturedAt",
                                  "captureStartedUptime", "frameHash", "screenshotWidth", "screenshotHeight"]
        var details: [String: Any] = [
            "version": 1, "algorithm": FrameComparison.algorithm,
            "before": first.metadata.filter { keys.contains($0.key) },
            "after": second.metadata.filter { keys.contains($0.key) },
            "contextMismatchKeys": differences,
            "beforeMissingContextKeys": contextKeys.filter { first.metadata[$0] == nil },
            "afterMissingContextKeys": contextKeys.filter { second.metadata[$0] == nil }
        ]
        // Preserve image validation and the context-mismatch short circuit.
        if differences.isEmpty {
            let reference = try first.fingerprint()
            let current = try second.fingerprint()
            let comparison = FrameComparison(reference: reference, current: current)
            equivalent = comparison.equivalent
            contextCompatible = comparison.dimensionsMatch
            frameChange = Self.change(comparison, current: current, screen: second.metadata["screenFrame"])
            details["pixelComparison"] = comparison.result
            details["referenceHash"] = reference.hash
            details["currentHash"] = current.hash
            details["reason"] = equivalent ? "equivalent" : "pixels_differ"
            details["pixelComparisonPerformed"] = true
        } else {
            equivalent = false
            contextCompatible = false
            frameChange = ["status": "context_mismatch", "contextMismatchKeys": differences]
            details["reason"] = "context_mismatch"
            details["pixelComparisonPerformed"] = false
        }
        details["equivalent"] = equivalent
        details["contextCompatible"] = contextCompatible
        details["pixelPolicy"] = "diagnostic_only"
        result = details
    }

    static func change(
        _ comparison: FrameComparison, current: FrameFingerprint, screen: Any?
    ) -> [String: Any] {
        guard comparison.dimensionsMatch else { return ["status": "dimensions_mismatch"] }
        var change: [String: Any] = [
            "status": comparison.equivalent ? "unchanged" : "changed",
            "changedPixels": comparison.changedPixels, "totalPixels": current.width * current.height
        ]
        guard let bounds = comparison.changedBounds else { return change }
        change["changedBoundsPixels"] = comparison.result["changedBoundsPixels"]
        if let raw = screen as? [String: Any], let rect = AXPSnapshot.rect(raw) {
            let scaleX = rect.width / CGFloat(current.width), scaleY = rect.height / CGFloat(current.height)
            change["changedBoundsPoints"] = [
                "x": rect.minX + bounds.minX * scaleX, "y": rect.minY + bounds.minY * scaleY,
                "width": bounds.width * scaleX, "height": bounds.height * scaleY
            ]
        }
        return change
    }
}

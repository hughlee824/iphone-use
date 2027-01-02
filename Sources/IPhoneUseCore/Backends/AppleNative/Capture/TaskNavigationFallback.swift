import Foundation

/// A task tap, search or reading swipe observes its destination. Once preview selection has
/// already spent the transition window, take a new native observation with
/// AX in parallel. This supplies evidence, never a stability or action proof.
enum TaskNavigationFallback {
    // Give a navigation stream two sampling windows after the transition
    // floor. Reading has its own momentum policy and keeps its original budget.
    static let firstFrameBudget: TimeInterval = PreviewTapRequest.tapFloor
        + 2 * NativePostActionStability.Policy.previewWindow.span
    static let readingBudget: TimeInterval = 0.90

    static func eligible(_ kind: PreviewActionKind, demand: AXDemand, elapsed: TimeInterval, error: String) -> Bool {
        kind == .tap && demand == .receipt && expired(elapsed, error)
    }

    static func reading(_ task: Bool, demand: AXDemand, elapsed: TimeInterval, error: String) -> Bool {
        task && demand == .reading && elapsed >= readingBudget && expired(elapsed, error)
    }

    private static func expired(_ elapsed: TimeInterval, _ error: String) -> Bool {
        error == "preview_unavailable" && elapsed.isFinite && elapsed >= firstFrameBudget
    }

    static func capture(elapsed: TimeInterval, read: () throws -> CapturedObservation) throws -> CapturedObservation? {
        let fresh: CapturedObservation
        do {
            fresh = try read()
        } catch let error as IPhoneUseError where NativePostActionStability.permitsFallback(error.code) {
            return nil
        }
        return sample(fresh, elapsed: elapsed)
    }

    static func sample(_ fresh: CapturedObservation, elapsed: TimeInterval) -> CapturedObservation {
        var metadata = fresh.metadata
        metadata["postActionStability"] = [
            "algorithm": "native-after-preview", "stable": false, "samples": 1,
            "reason": "single_native_sample", "previewElapsedMs": elapsed * 1000,
            "automaticReplayAllowed": false
        ] as [String: Any]
        return CapturedObservation(nodes: fresh.nodes, metadata: metadata, screenshot: fresh.screenshot,
                                   validatedPixels: fresh.validatedPixels, decodedInputImage: fresh.decodedInputImage)
    }
}

extension PreparedActionPreview {
    func fallbackDemand(after elapsed: TimeInterval, failure: String) -> AXDemand? {
        if taskNavigationReceipt,
           TaskNavigationFallback.eligible(kind, demand: demand, elapsed: elapsed, error: failure) {
            return .navigation
        }
        if kind == .swipe,
           TaskNavigationFallback.reading(taskReading, demand: demand, elapsed: elapsed, error: failure) {
            return .reading
        }
        return nil
    }
}

import Foundation
import IPhoneUseRunnerSupport

extension PreviewTapSelection {
    // The final video sample can still be coasting when the window expires. Defer the
    // only AX read until a fresh native pair samples the landing position.
    func needsReadingRecovery(for demand: AXDemand) -> Bool {
        demand == .reading && stability["stable"] as? Bool == false
            && stability["stableOutsideRegion"] as? Bool != true
            && stability["reason"] as? String == "dynamic_or_transitioning"
    }

    /// Select the exact decoded frame that completed the continuous stability window.
    /// Publication still verifies the pin, pixel hash, live lease, geometry and generation.
    func canExportDirectly(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        let span = NativePostActionStability.Policy.previewWindow.span
        return stability["stable"] as? Bool == true && stability["frameHash"] is String
            && completed.last == sample.completed && decision >= sample.completed
            && now >= decision && now - sample.completed < span
    }
}

extension PreparedPreviewFrame {
    func exportSettled(_ selection: PreviewTapSelection, context: ScreenContext,
                       identity: (device: String, generation: String)) throws -> CapturedObservation {
        let frame = try pixels(sample: selection.sample, context: context, identity: identity)
        guard let lease = frame.metadata["previewGuardLease"] as? String, !lease.isEmpty,
              let hash = frame.validatedPixels?.hash, hash == selection.stability["frameHash"] as? String else {
            throw PreviewSampleClient.unavailable
        }
        var metadata = frame.metadata
        metadata["postActionStability"] = selection.stability
        metadata["previewStabilityProcess"] = "capture"
        if selection.stability["stable"] as? Bool == true {
            metadata["previewSettledFrameSequence"] = selection.sample.sequence
            metadata["exportedSettledFrame"] = true
        }
        return CapturedObservation(nodes: [], metadata: metadata, screenshot: frame.screenshot,
                                   validatedPixels: frame.validatedPixels)
    }
}

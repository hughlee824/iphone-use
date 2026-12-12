import Foundation
import IPhoneUseRunnerSupport

// Home may leave the previous app unchanged for longer than the entire quiet window.
// Use the exact guard read for this dispatch, even if consecutive PNGs had identical pixels.
struct PreviewHomeGuard {
    let proof: PreviewGuardProof
    let pixels: FrameFingerprint

    func verifyOrientation(of sample: PreviewFrameDescriptor) throws {
        guard let epoch = proof.sample.decoderOrientationEpoch, sample.decoderOrientationEpoch == epoch,
            sample.rotation == proof.sample.rotation else { throw PreviewSampleClient.unavailable }
    }

    func changed(to current: FrameFingerprint) throws -> Bool {
        let comparison = FrameComparison(reference: pixels, current: current)
        guard comparison.dimensionsMatch else { throw PreviewSampleClient.unavailable }
        let fraction = Double(comparison.changedPixels) / Double(current.width * current.height)
        return fraction > ScreenGuard.Policy().maxScreenChange
    }
}

extension NativePreview {
    // Preview queue only. An aborted input or a caller skipping observation must not retain
    // a full screen indefinitely. An older expiry cannot discard a newer guard.
    func retainHomeGuard(_ proof: PreviewGuardProof, pixels: FrameFingerprint) {
        homeGuard = PreviewHomeGuard(proof: proof, pixels: pixels)
        let id = proof.sample.pin
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.homeGuard?.proof.sample.pin == id { self?.homeGuard = nil }
        }
    }

    func takeHomeGuard(_ request: PreviewTapRequest, generation expected: String) throws -> PreviewHomeGuard? {
        guard request.kind == .home else { return nil }
        guard generation == expected, let baseline = homeGuard,
            baseline.proof.sample.pin == request.homeGuardID,
            baseline.proof.sample.rotation == request.rotation,
            let current = receiver?.snapshots?.previewFrame(includeReducedResolution: true),
            baseline.proof.sample.decoderOrientationEpoch == current.decoderOrientationEpoch,
            baseline.proof.sample.completed <= request.release,
            (baseline.proof.idleCheckedAt ?? 0) <= request.release,
            baseline.proof.context.matches(request.context) else { throw PreviewSampleClient.unavailable }
        homeGuard = nil
        return baseline
    }
}

import Foundation
import IPhoneUseRunnerSupport

extension PreparedPreviewFrame {
    // Only a previous observation from this same live preview may authorize a guard read.
    func guardFrame(context: ScreenContext, source: [String: Any], identity: (device: String, generation: String),
                    deadline: Double, allowIdle: Bool = false, home: Bool = false) throws -> CapturedObservation {
        let started = ProcessInfo.processInfo.systemUptime
        guard deadline.isFinite, deadline > started, context.valid,
            source["captureSource"] as? String == "preview_decoded_frame",
            source["previewGeneration"] as? String == state.generation,
            source["deviceID"] as? String == identity.device,
            source["sessionGeneration"] as? String == identity.generation,
            let geometry = source["previewObservationGeometry"] as? String, !geometry.isEmpty,
            let completed = source["previewFrameCompletedUptime"] as? Double, completed > 0, completed <= started,
            let sequence = source["previewFrameSequence"] as? Int, sequence > 0,
            let lease = source["previewGuardLease"] as? String, !lease.isEmpty
        else { throw PreviewInputFailure.binding.error }
        let binding = PreviewObservationBinding(identity: identity, previewGeneration: state.generation,
                                                geometry: geometry, lease: lease)
        return try readFullFrame(binding, deadline: deadline, allowIdle: allowIdle, home: home) { proof in
            let sample = proof.sample
            let same = proof.idleCheckedAt != nil && sample.sequence == sequence && sample.completed == completed
                && proof.hash == source["frameHash"] as? String
            guard same || (sample.completed > completed && sample.sequence > sequence) else {
                throw PreviewInputFailure.proof.error
            }
            guard context.matches(proof.context),
                sample.displayID == source["displayID"] as? UInt64,
                sample.uniqueID == source["displayUniqueID"] as? String,
                sample.rotation == source["displayRotation"] as? String,
                sample.nativeRotation == source["nativeRotation"] as? String,
                sample.scale == source["pointScale"] as? Double,
                sample.nativeWidth == source["screenshotWidth"] as? Int,
                sample.nativeHeight == source["screenshotHeight"] as? Int else {
                throw PreviewInputFailure.geometry.error
            }
        }
    }

    // The prior pixel comparison stays authoritative. This bounded read rejects a revoked stream or
    // geometry and a frame that expired while the caller was doing additional target checks.
    func verifyGuardFrame(_ frame: CapturedObservation, deadline: Double) throws {
        let now = ProcessInfo.processInfo.systemUptime, metadata = frame.metadata
        let idle = metadata["idleTapCheckedAt"] as? Double
        guard deadline.isFinite, now < deadline, metadata["previewGeneration"] as? String == state.generation,
            let geometry = metadata["previewObservationGeometry"] as? String,
            let device = metadata["deviceID"] as? String, let lease = metadata["previewGuardLease"] as? String,
            let first = metadata["captureStartedUptime"] as? Double,
            let completed = metadata["previewFrameCompletedUptime"] as? Double,
            PreviewGuardProof.fresh(first: idle ?? first, completed: idle ?? completed, now: now)
        else { throw PreviewInputFailure.invalidated.error }
        let (body, response) = try state.fetch(budget: min(0.5, deadline - now), verifyingInput: true, query: [
            idle == nil ? URLQueryItem(name: "observationGeometry", value: "1")
                : URLQueryItem(name: "idleTapGeometry", value: geometry),
            URLQueryItem(name: "inputDevice", value: PreviewGuardProof.digest(device))
        ])
        let status = try jsonObject(body), finished = ProcessInfo.processInfo.systemUptime
        guard response.value(forHTTPHeaderField: "X-Preview-Guard-Lease") == lease,
            status["generation"] as? String == state.generation else { throw PreviewInputFailure.binding.error }
        if idle != nil {
            guard let current = status["idleTapSequence"] as? Int,
                current == metadata["previewFrameSequence"] as? Int else { throw PreviewInputFailure.invalidated.error }
        }
        guard status["state"] as? String == "streaming", status["mediaHealthy"] as? Bool == true,
            status["observationGeometry"] as? String == geometry, finished < deadline,
            PreviewGuardProof.fresh(first: idle ?? first, completed: idle ?? completed, now: finished)
        else { throw PreviewInputFailure.invalidated.error }
    }
}

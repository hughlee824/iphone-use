import Foundation
import IPhoneUseRunnerSupport

struct PreviewObservationBinding {
    let identity: (device: String, generation: String)
    let previewGeneration: String
    let geometry: String
    let lease: String
    var context: ScreenContext?
    var rotation: String?

    func matches(_ source: [String: Any]) -> Bool {
        source["deviceID"] as? String == identity.device
            && source["sessionGeneration"] as? String == identity.generation
            && source["captureSource"] as? String == "preview_decoded_frame"
            && source["previewGeneration"] as? String == previewGeneration
            && source["previewGuardLease"] as? String == lease
            && source["previewObservationGeometry"] as? String == geometry
    }
}

extension PreparedPreviewFrame {
    // Read before starting either AX or the pixel request. This also detects a rotation or owner change
    // between the start of the AX read and the delivery of the first new full-size video frame.
    func observationBinding(identity: (device: String, generation: String),
                            deadline: Double) throws -> PreviewObservationBinding {
        let now = ProcessInfo.processInfo.systemUptime
        guard deadline.isFinite, deadline > now else { throw PreviewSampleClient.unavailable }
        let (body, response) = try state.fetch(budget: min(0.5, deadline - now), query: [
            URLQueryItem(name: "observationGeometry", value: "1"),
            URLQueryItem(name: "inputDevice", value: PreviewGuardProof.digest(identity.device))
        ])
        let facts = try jsonObject(body)
        guard facts["state"] as? String == "streaming", facts["mediaHealthy"] as? Bool == true,
            facts["generation"] as? String == state.generation,
            let geometry = facts["observationGeometry"] as? String, !geometry.isEmpty,
            let lease = response.value(forHTTPHeaderField: "X-Preview-Guard-Lease"), !lease.isEmpty,
            ProcessInfo.processInfo.systemUptime < deadline else { throw PreviewSampleClient.unavailable }
        let context = (facts["observationContext"] as? [String: Any]).flatMap {
            try? JSONDecoder().decode(ScreenContext.self, from: jsonData($0))
        }
        return .init(identity: identity, previewGeneration: state.generation, geometry: geometry, lease: lease,
                     context: context, rotation: facts["observationRotation"] as? String)
    }

    func observationFrame(_ binding: PreviewObservationBinding, deadline: Double) throws -> CapturedObservation {
        try readFullFrame(binding, deadline: deadline) { _ in }
    }

    // AX can legitimately take longer than the lifetime of an input guard. Require fresh *current*
    // geometry and the same live media owner here. A subsequent action independently validates its target.
    func verifyObservation(_ binding: PreviewObservationBinding, frame: CapturedObservation,
                           deadline: Double) throws {
        guard binding.matches(frame.metadata) else {
            throw PreviewSampleClient.unavailable
        }
        let current = try observationBinding(identity: binding.identity, deadline: deadline)
        guard current.previewGeneration == binding.previewGeneration, current.geometry == binding.geometry,
            current.lease == binding.lease else { throw PreviewSampleClient.unavailable }
    }

    func readFullFrame(_ binding: PreviewObservationBinding, deadline: Double,
                       forInput: Bool = false, allowIdle: Bool = false,
                       validate: (PreviewGuardProof) throws -> Void) throws -> CapturedObservation {
        let started = ProcessInfo.processInfo.systemUptime
        guard deadline.isFinite, deadline > started, binding.previewGeneration == state.generation else {
            throw PreviewSampleClient.unavailable
        }
        let device = URLQueryItem(name: "inputDevice", value: PreviewGuardProof.digest(binding.identity.device))
        var query = [device, URLQueryItem(name: "geometry", value: binding.geometry)]
        if allowIdle { query.append(URLQueryItem(name: "idleTap", value: "1")) }
        let (png, response) = try input.fetch(budget: min(1, deadline - started), query: query)
        guard response.value(forHTTPHeaderField: "X-Preview-Guard-Lease") == binding.lease else {
            throw PreviewInputFailure.binding.error
        }
        let proof = try PreviewGuardProof.decode(response, started: started, allowIdle: allowIdle)
        let sample = proof.sample
        guard sample.observationGeometry == binding.geometry else { throw PreviewInputFailure.geometry.error }
        try validate(proof)
        let image = try pixels(png: png, sample: sample, context: proof.context, identity: binding.identity,
                               forInput: forInput)
        let now = ProcessInfo.processInfo.systemUptime
        guard image.validatedPixels?.hash == proof.hash else { throw PreviewInputFailure.proof.error }
        guard now < deadline,
            PreviewGuardProof.fresh(first: proof.idleCheckedAt ?? sample.firstPacket,
                                    completed: proof.idleCheckedAt ?? sample.completed, now: now)
        else { throw PreviewInputFailure.invalidated.error }
        var metadata = image.metadata
        metadata["previewGuardLease"] = binding.lease
        metadata["idleTapCheckedAt"] = proof.idleCheckedAt
        metadata["captureTimingsMs"] = ["total": (now - started) * 1000]
        return CapturedObservation(nodes: [], metadata: metadata, screenshot: image.screenshot,
                                   validatedPixels: image.validatedPixels, decodedInputImage: image.decodedInputImage)
    }
}

private extension PreviewGuardProof {
    static func decode(_ response: HTTPURLResponse, started: Double, allowIdle: Bool) throws -> Self {
        guard let header = response.value(forHTTPHeaderField: "X-Preview-Guard"),
            let data = Data(base64Encoded: header),
            let proof = try? JSONDecoder().decode(Self.self, from: data), proof.context.valid, proof.sample.sequence > 0
        else { throw PreviewInputFailure.proof.error }
        let sample = proof.sample
        if let checked = proof.idleCheckedAt {
            guard allowIdle, checked >= started, sample.firstPacket > 0, sample.firstPacket <= sample.completed,
                sample.completed <= checked else { throw PreviewInputFailure.proof.error }
        } else if sample.firstPacket < started { throw PreviewInputFailure.proof.error }
        return proof
    }
}

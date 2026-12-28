import Foundation
import IPhoneUseRunnerSupport

struct PreparedPreviewFrame {
    let settle: PreviewSampleClient
    let refresh: PreviewSampleClient
    let selected: PreviewSampleClient
    let baseline: PreviewSampleClient
    let input: PreviewSampleClient
    let state: PreviewSampleClient

    init(status: [String: Any]) throws {
        let readiness = try PreviewSampleClient(status: status, resource: "pin", mime: "application/json")
        settle = try PreviewSampleClient(status: status, resource: "tap-settle", mime: "application/json")
        refresh = try PreviewSampleClient(status: status, resource: "tap-refresh", mime: "application/json")
        selected = try PreviewSampleClient(status: status, resource: "selected", mime: "image/png")
        baseline = try PreviewSampleClient(status: status, resource: "input-frame", mime: "application/json")
        input = try PreviewSampleClient(status: status, resource: "input-frame", mime: "image/png")
        state = try PreviewSampleClient(status: status, resource: "state", mime: "application/json")
        let (data, _) = try readiness.fetch(budget: 1)
        guard (try jsonObject(data))["pin"] is String else { throw PreviewSampleClient.unavailable }
    }

    // AX may span a rotation after the PNG was already exported. Check the binding and live decoded
    // orientation again, including an intervening rotation that returned to the original direction.
    func verifyPublication(of frame: CapturedObservation, sample: PreviewFrameDescriptor) throws {
        let lease = frame.metadata["previewGuardLease"] as? String
        var query = [URLQueryItem(name: "observationGeometry", value: "1")]
        if let device = frame.metadata["deviceID"] as? String, lease != nil {
            query.append(URLQueryItem(name: "inputDevice", value: PreviewGuardProof.digest(device)))
        }
        let (body, response) = try state.fetch(budget: 0.5, query: query)
        let status = try jsonObject(body)
        guard lease == nil || response.value(forHTTPHeaderField: "X-Preview-Guard-Lease") == lease,
            status["state"] as? String == "streaming", status["mediaHealthy"] as? Bool == true,
            status["generation"] as? String == state.generation,
            frame.metadata["previewGeneration"] as? String == state.generation,
            let geometry = sample.observationGeometry, status["observationGeometry"] as? String == geometry,
            frame.metadata["previewObservationGeometry"] as? String == geometry
        else { throw PreviewSampleClient.unavailable }
    }

    func pixels(sample: PreviewFrameDescriptor, context: ScreenContext,
                identity: (device: String, generation: String)) throws -> CapturedObservation {
        let query = URLQueryItem(name: "inputDevice", value: PreviewGuardProof.digest(identity.device))
        let (png, response) = try selected.fetch(budget: 1, pin: sample.pin, query: [query])
        let frame = try pixels(png: png, sample: sample, context: context, identity: identity)
        var metadata = frame.metadata
        metadata["previewGuardLease"] = response.value(forHTTPHeaderField: "X-Preview-Guard-Lease")
        return CapturedObservation(nodes: [], metadata: metadata, screenshot: png,
                                   validatedPixels: frame.validatedPixels)
    }

    func pixels(png: Data, sample: PreviewFrameDescriptor, context: ScreenContext,
                identity: (device: String, generation: String), forInput: Bool = false) throws -> CapturedObservation {
        let scale = sample.scale, pin = sample.pin
        guard scale > 0,
            abs(context.screen.width * scale - Double(sample.nativeWidth)) < 1,
            abs(context.screen.height * scale - Double(sample.nativeHeight)) < 1
        else { throw PreviewSampleClient.unavailable }
        let image = try NativeCaptureImage(png: png, forInput: forInput)
        let fingerprint = image.fingerprint
        guard fingerprint.width == sample.nativeWidth, fingerprint.height == sample.nativeHeight else {
            throw PreviewSampleClient.unavailable
        }
        let wallOffset = Date().timeIntervalSince1970 - ProcessInfo.processInfo.systemUptime
        let metadata: [String: Any] = [
            "deviceID": identity.device, "sessionGeneration": identity.generation,
            "backend": "apple-native", "scope": "screen",
            "captureSource": "preview_decoded_frame", "previewFrameSequence": sample.sequence,
            "captureID": pin.uuidString, "frameHash": fingerprint.hash,
            "previewGeneration": state.generation, "previewFrameCompletedUptime": sample.completed,
            "previewObservationGeometry": sample.observationGeometry as Any? ?? NSNull(),
            "previewDecoderOrientationEpoch": sample.decoderOrientationEpoch as Any? ?? NSNull(),
            "captureStartedUptime": sample.firstPacket, "captureStartedAt": wallOffset + sample.firstPacket,
            "captureCompletedAt": wallOffset + sample.completed, "screenshotCapturedAt": wallOffset + sample.completed,
            "screenshotWidth": fingerprint.width, "screenshotHeight": fingerprint.height, "pointScale": scale,
            "coordinateSpace": "screen_points", "displayID": sample.displayID,
            "displayUniqueID": sample.uniqueID as Any? ?? NSNull(), "displayRotation": sample.rotation,
            "nativeRotation": sample.nativeRotation,
            "screenFrame": try jsonObject(JSONEncoder().encode(context.screen)),
            "screenContext": try jsonObject(JSONEncoder().encode(context))
        ]
        return CapturedObservation(nodes: [], metadata: metadata, screenshot: png, validatedPixels: fingerprint,
                                   decodedInputImage: image.decodedInputImage)
    }
}

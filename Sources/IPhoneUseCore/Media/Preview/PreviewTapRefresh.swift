import Foundation
import IPhoneUseRunnerSupport
import Network

struct PreviewTapReference {
    let request: PreviewTapRequest
    let sample: PreviewFrameDescriptor
    let pixels: FrameFingerprint
    var homeGuard: PreviewHomeGuard?

    func validateRefresh(_ current: FrameFingerprint) throws {
        guard request.kind == .home else { return }
        guard let homeGuard, try current.hash == pixels.hash || homeGuard.changed(to: current)
        else { throw PreviewSampleClient.unavailable }
    }
}

extension PreviewFrameDescriptor {
    func succeeds(_ earlier: Self) -> Bool {
        pin != earlier.pin && sequence > earlier.sequence && firstPacket > earlier.firstPacket
            && completed > earlier.completed && firstPacket <= completed && rotation == earlier.rotation
            && displayID == earlier.displayID && uniqueID == earlier.uniqueID
            && nativeRotation == earlier.nativeRotation
            && nativeWidth == earlier.nativeWidth && nativeHeight == earlier.nativeHeight && scale == earlier.scale
            && observationGeometry != nil && observationGeometry == earlier.observationGeometry
    }
}

extension NativePreview {
    func sendRefreshedTap(_ connection: NWConnection, target: String) {
        let query = URLComponents(string: "http://localhost" + target)?.queryItems
        let id = query?.first(where: { $0.name == "after" })?.value.flatMap(UUID.init(uuidString:))
        guard !selectionPending, query?.first(where: { $0.name == "generation" })?.value == generation,
            let pin = pinnedFrame, let reference = pin.tapReference,
            pin.available(id: id, binding: bindingGeneration, now: ProcessInfo.processInfo.systemUptime) else {
            send(connection, code: "409 Conflict", type: "text/plain", data: Data()); return
        }
        publishTapPin(connection) { expected in
            try self.refreshTap(reference, generation: expected, connection: connection)
        }
    }

    private func refreshTap(_ reference: PreviewTapReference, generation: String, connection: NWConnection) throws
        -> (pin: PreviewPinnedFrame, receipt: Data) {
        // Usually the decoder already has a newer picture. Bound the read if the stream stalls.
        let deadline = ProcessInfo.processInfo.systemUptime + NativePostActionStability.Policy.previewWindow.span
        var lastRead = reference.sample.completed
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let next = try queue.sync(execute: {
                try tapCandidate(reference.request, generation: generation, after: &lastRead,
                                 connection: connection)
            }) {
                guard next.sample.succeeds(reference.sample) else { throw PreviewSampleClient.unavailable }
                let context = try jsonObject(JSONEncoder().encode(reference.request.context))
                let current = try decodedTapPixels(next, generation: generation, context: context).fingerprint()
                try reference.validateRefresh(current)
                let comparison = FrameComparison(reference: reference.pixels, current: current)
                let change = AXPScreenComparison.change(comparison, current: current, screen: context["screen"])
                return (next.pin, try jsonData(["selected": jsonObject(JSONEncoder().encode(next.sample)),
                    "after": reference.sample.pin.uuidString, "referenceHash": reference.pixels.hash,
                    "frameHash": current.hash, "change": change]))
            }
            Thread.sleep(forTimeInterval: 0.004)
        }
        throw PreviewSampleClient.unavailable
    }
}

extension PreparedPreviewFrame {
    func exportTap(_ selection: PreviewTapSelection, context: ScreenContext,
                   identity: (device: String, generation: String)) throws -> CapturedObservation {
        let after = selection.sample.pin.uuidString
        let (data, _) = try refresh.fetch(budget: 1, query: [URLQueryItem(name: "after", value: after)])
        let receipt = try jsonObject(data)
        guard receipt["after"] as? String == after, let referenceHash = receipt["referenceHash"] as? String,
            referenceHash == selection.stability["frameHash"] as? String,
            let descriptor = receipt["selected"] as? [String: Any], let change = receipt["change"] as? [String: Any],
            let status = change["status"] as? String, ["changed", "unchanged"].contains(status)
        else { throw PreviewSampleClient.unavailable }
        let sample = try JSONDecoder().decode(PreviewFrameDescriptor.self, from: jsonData(descriptor))
        guard sample.succeeds(selection.sample) else { throw PreviewSampleClient.unavailable }
        let frame = try pixels(sample: sample, context: context, identity: identity)
        guard let hash = frame.validatedPixels?.hash, hash == receipt["frameHash"] as? String else {
            throw IPhoneUseError("preview_pixel_mismatch", "Exported pixels differ from the refreshed frame")
        }
        var metadata = frame.metadata
        metadata["postActionStability"] = AXPObservation.revalidated(
            selection.stability, change: change, frameHash: hash)
        metadata["previewStabilityProcess"] = "capture"
        metadata["previewSettledFrameSequence"] = selection.sample.sequence
        return CapturedObservation(nodes: [], metadata: metadata, screenshot: frame.screenshot,
                                   validatedPixels: frame.validatedPixels)
    }
}

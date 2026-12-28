import CoreImage
import Foundation
import IPhoneUseRunnerSupport
import Network

struct PreviewTapSelection {
    let sample: PreviewFrameDescriptor
    let stability: [String: Any]
    let completed: [Double]
    let decision: Double
}

extension PreparedPreviewFrame {
    func selectTap(_ request: PreviewTapRequest) throws -> PreviewTapSelection {
        let payload = try JSONEncoder().encode(request).base64EncodedString()
        let (data, _) = try settle.fetch(budget: 2.5, query: [URLQueryItem(name: "request", value: payload)])
        let receipt = try jsonObject(data)
        guard let selection = receipt["selected"] as? [String: Any],
              let stability = receipt["stability"] as? [String: Any],
              let decision = receipt["decision"] as? Double, let times = receipt["completed"] as? [Double]
        else { throw PreviewSampleClient.unavailable }
        let sample = try JSONDecoder().decode(PreviewFrameDescriptor.self, from: jsonData(selection))
        let algorithm = stability["algorithm"] as? String
        let reader = request.readerPair == true && request.validFloor
            && ((algorithm == PreviewReadingPair.algorithm && times.count >= 2)
                || PreviewReadingWindow.qualifies(stability, count: times.count))
        guard algorithm == NativePostActionStability.Policy.previewWindow.algorithm || reader,
            sample.firstPacket >= request.earliestFirstPacket, sample.rotation == request.rotation,
            times.last == sample.completed,
            times.count == stability["samples"] as? Int, sample.completed <= decision else {
            throw PreviewSampleClient.unavailable
        }
        return PreviewTapSelection(sample: sample, stability: stability, completed: times, decision: decision)
    }
}

extension NativePreview {
    private static let tapContext = CIContext(options: [.cacheIntermediates: false])
    typealias Candidate = (pin: PreviewPinnedFrame, sample: PreviewFrameDescriptor)

    func sendSettledTap(_ connection: NWConnection, target: String) {
        let query = URLComponents(string: "http://localhost" + target)?.queryItems
        guard !selectionPending, query?.first(where: { $0.name == "generation" })?.value == generation,
            let payload = query?.first(where: { $0.name == "request" })?.value,
            let data = Data(base64Encoded: payload),
            let request = try? JSONDecoder().decode(PreviewTapRequest.self, from: data), request.context.valid,
            request.validFloor,
            (0...2).contains(ProcessInfo.processInfo.systemUptime - request.release) else {
            send(connection, code: "409 Conflict", type: "text/plain", data: Data()); return
        }
        publishTapPin(connection) { expected in
            if request.readerPair == true {
                return try self.settleReader(request, generation: expected, connection: connection)
            }
            return try self.settleTap(request, generation: expected, connection: connection)
        }
    }

    func publishTapPin(_ connection: NWConnection,
                       make: @escaping (String) throws -> (pin: PreviewPinnedFrame, receipt: Data)) {
        selectionConnection = ObjectIdentifier(connection)
        let expected = generation, geometryEpoch = observationGeometryEpoch
        encoderQueue.async { [self] in
            let result = try? make(expected)
            queue.async { [self] in
                selectionConnection = nil
                guard !closed, generation == expected, observationGeometryEpoch == geometryEpoch,
                    receiver?.health()["healthy"] as? Bool == true,
                    let result, result.pin.binding == bindingGeneration,
                    connections[ObjectIdentifier(connection)] != nil else {
                    send(connection, code: "409 Conflict", type: "text/plain", data: Data()); return
                }
                pinnedFrame = result.pin
                if result.pin.tapReference?.transitionGuard != nil {
                    let id = result.pin.id
                    queue.asyncAfter(deadline: .now() + 2) { [weak self] in
                        if self?.pinnedFrame?.id == id { self?.pinnedFrame = nil }
                    }
                }
                send(connection, type: "application/json", data: result.receipt)
            }
        }
    }

    private func settleTap(_ request: PreviewTapRequest, generation: String, connection: NWConnection) throws
        -> (pin: PreviewPinnedFrame, receipt: Data) {
        var latest: Candidate?, completed: [Double] = []
        var navigationPackets: [Double] = []
        var lastRead = request.release
        let context = try jsonObject(JSONEncoder().encode(request.context))
        let region = queue.sync {
            request.regionForObservation { self.persistentRegion(before: $0, rotation: request.rotation,
                                                                 context: request.context) }
        }
        let baseline = try queue.sync { try self.takeHomeGuard(request, generation: generation) }
        var awaitingChange = baseline
        let started = ProcessInfo.processInfo.systemUptime
        let frame = try NativePostActionStability.capture(policy: .previewWindow, previewGeneration: generation,
            reading: request.reading == true, earliestFirstPacket: request.earliestFirstPacket,
            ignoring: request.ignoring,
            sourceContext: request.context, persistentRegion: region, homeChanged: baseline?.changed,
            checkCancellation: {}, sample: { cutoff in
                let deadline = request.candidateDeadline(started: started, cutoff: cutoff, hasFrame: latest != nil,
                                                         times: navigationPackets)
                while let candidate = try self.nextTapCandidate(request, generation: generation, after: &lastRead,
                                                                 connection: connection, until: deadline) {
                    try baseline?.verifyOrientation(of: candidate.sample)
                    let pixels = try self.decodedTapPixels(candidate, generation: generation, context: context)
                    if let baseline = awaitingChange {
                        guard try baseline.changed(to: pixels.fingerprint()) else { continue }
                        awaitingChange = nil
                    }
                    if request.navigationReceipt == true {
                        if let prior = latest?.sample, !candidate.sample.succeeds(prior)
                            || prior.decoderOrientationEpoch != candidate.sample.decoderOrientationEpoch {
                            navigationPackets.removeAll(keepingCapacity: true)
                        }
                        navigationPackets.append(candidate.sample.firstPacket)
                    }
                    completed.append(candidate.sample.completed)
                    latest = candidate
                    return pixels
                }
                throw IPhoneUseError("capture_timeout", "No distinct post-release decoded frame before the deadline")
            })
        let decision = ProcessInfo.processInfo.systemUptime
        guard let latest, frame.metadata["captureID"] as? String == latest.pin.id.uuidString,
            let stability = frame.metadata["postActionStability"] else { throw PreviewSampleClient.unavailable }
        var pin = latest.pin
        pin.tapReference = try PreviewTapReference(request: request, sample: latest.sample,
                                                   pixels: frame.fingerprint(), transitionGuard: baseline)
        return (pin, try jsonData(["selected": jsonObject(JSONEncoder().encode(latest.sample)),
                                     "completed": completed, "stability": stability, "decision": decision]))
    }

    func nextTapCandidate(_ request: PreviewTapRequest, generation: String, after lastRead: inout Double,
                          connection: NWConnection, until deadline: Double) throws -> Candidate? {
        try frameEvents.wait(until: deadline) { _ in
            try queue.sync {
                try tapCandidate(request, generation: generation, after: &lastRead, connection: connection)
            }
        }
    }

    // Called on the preview queue. The immutable candidate can be rendered off-queue.
    func tapCandidate(_ request: PreviewTapRequest, generation expected: String, after lastRead: inout Double,
                      connection: NWConnection) throws -> Candidate? {
        guard !closed, error == nil, generation == expected, connections[ObjectIdentifier(connection)] != nil,
            let display, let receiver, receiver.health()["healthy"] as? Bool == true else {
            throw PreviewSampleClient.unavailable
        }
        return try tapCandidate(receiver.snapshots?.previewFrame(includeReducedResolution: true),
                                display: display, request: request, after: &lastRead,
                                now: ProcessInfo.processInfo.systemUptime)
    }

    func tapCandidate(_ frame: NativeVideoSnapshot.Frame?, display: NativeDisplay, request: PreviewTapRequest,
                      after lastRead: inout Double, now: Double) throws -> Candidate? {
        guard let frame, frame.completedAt > lastRead,
            NativeVideoSnapshot.isFresh(frame, after: request.release, now: now) else { return nil }
        if frame.image.isReducedResolution {
            // A downscaled active rectangle is a gap only on a verified, native-size canvas.
            // The rendered preview may have rounded edges; never use those resampled pixels.
            guard display.rotation == request.rotation,
                abs(request.context.screen.width * display.scale - display.pixelWidth) < 1,
                abs(request.context.screen.height * display.scale - display.pixelHeight) < 1,
                observationGeometry(frame, display: display, allowReducedResolution: true) != nil
            else { throw PreviewSampleClient.unavailable }
            lastRead = frame.completedAt
            throw PreviewSampleInterruption.reducedResolution
        }
        let candidate = try fullCandidate(frame, display: display, rotation: request.rotation, context: request.context)
        // The decoder may have replaced a reduced frame before the next poll. Consume its
        // boundary first, then let this full-size frame start a new window on the next read.
        if let reduced = frame.lastReducedCompletedAt, reduced > lastRead {
            lastRead = reduced
            throw PreviewSampleInterruption.reducedResolution
        }
        lastRead = frame.completedAt
        return candidate
    }

    func fullCandidate(_ frame: NativeVideoSnapshot.Frame, display: NativeDisplay, rotation: String,
                       context: ScreenContext) throws -> Candidate {
        let oriented = try Self.orientedImage(frame, bound: display)
        let extent = oriented.image.extent
        guard oriented.sourceScale == 1, oriented.rotation == rotation,
            let geometry = observationGeometry(frame, display: display),
            abs(context.screen.width * display.scale - extent.width) < 1,
            abs(context.screen.height * display.scale - extent.height) < 1 else {
            throw PreviewSampleClient.unavailable
        }
        let pin = PreviewPinnedFrame(binding: bindingGeneration, image: oriented.image, completed: frame.completedAt)
        let sample = PreviewFrameDescriptor(firstPacket: frame.firstPacketAt, completed: frame.completedAt,
            displayID: display.id, nativeWidth: Int(extent.width.rounded()), nativeHeight: Int(extent.height.rounded()),
            rotation: oriented.rotation,
            scale: display.scale, uniqueID: display.uniqueID, nativeRotation: display.nativeRotation,
            pin: pin.id, sequence: frame.sequence, observationGeometry: geometry,
            decoderOrientationEpoch: frame.decoderOrientationEpoch)
        return (pin, sample)
    }

    func decodedTapPixels(_ candidate: Candidate, generation: String, context: [String: Any]) throws
        -> CapturedObservation {
        let image = candidate.pin.image, sample = candidate.sample
        guard let cgImage = Self.tapContext.createCGImage(image, from: image.extent, format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { throw PreviewSampleClient.unavailable }
        let pixels = try FrameFingerprint(orientedImage: cgImage)
        let metadata: [String: Any] = ["previewFrameCompletedUptime": sample.completed,
            "captureStartedUptime": sample.firstPacket, "previewFrameSequence": sample.sequence,
            "captureID": candidate.pin.id.uuidString,
            "previewGeneration": generation,
            "captureSource": "preview_decoded_frame", "screenContext": context, "displayID": sample.displayID,
            "displayUniqueID": sample.uniqueID as Any? ?? NSNull(), "displayRotation": sample.rotation,
            "nativeRotation": sample.nativeRotation, "previewObservationGeometry": sample.observationGeometry ?? ""]
        return CapturedObservation(nodes: [], metadata: metadata, screenshot: Data(), validatedPixels: pixels)
    }
}

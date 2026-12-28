import Foundation
import IPhoneUseRunnerSupport
import Network

/// Decoders can omit intermediate stationary frames. A document scroll can compare
/// two distinct, quiet landings. This never replaces a live input check or Home proof.
struct PreviewReadingPair {
    static let algorithm = "apple-preview-reading-pair-v1"
    static let span = 0.085
    private var anchor: (PreviewFrameDescriptor, FrameFingerprint)?
    private(set) var times: [Double] = []

    mutating func interrupt() { anchor = nil }

    mutating func consider(_ sample: PreviewFrameDescriptor, pixels: FrameFingerprint,
                           request: PreviewTapRequest, now: Double) throws -> [String: Any]? {
        guard request.reading == true, request.kind == .swipe, request.readerPair == true,
              sample.firstPacket > request.release, sample.firstPacket <= sample.completed,
              sample.completed <= now, sample.rotation == request.rotation else {
            throw PreviewSampleClient.unavailable
        }
        guard sample.firstPacket >= request.earliestFirstPacket - Self.span else { return nil }
        times.append(sample.completed)
        guard let (initial, first) = anchor else {
            anchor = (sample, pixels)
            return nil
        }
        guard sample.succeeds(initial), initial.decoderOrientationEpoch == sample.decoderOrientationEpoch else {
            throw PreviewSampleClient.unavailable
        }
        let comparison = FrameComparison(reference: first, current: pixels)
        let elapsed = sample.completed - initial.completed
        guard elapsed < 0.35, comparison.equivalent else {
            anchor = (sample, pixels)
            return nil
        }
        guard elapsed >= Self.span, sample.firstPacket >= request.earliestFirstPacket,
              now - sample.completed < 0.1 else { return nil }
        return ["algorithm": Self.algorithm, "stable": true, "reason": "stable", "frameHash": pixels.hash,
                "samples": times.count, "requiredFrames": 2, "requiredStableMs": Self.span * 1000,
                "stableForMs": elapsed * 1000, "automaticReplayAllowed": false]
    }
}

extension NativePreview {
    func settleReader(_ request: PreviewTapRequest, generation: String, connection: NWConnection) throws
        -> (pin: PreviewPinnedFrame, receipt: Data) {
        let context = try jsonObject(JSONEncoder().encode(request.context))
        let cutoff = request.release + 1.05
        var lastRead = request.release
        var pair = PreviewReadingPair()
        var window = PreviewReadingWindow()
        while ProcessInfo.processInfo.systemUptime < cutoff {
            do {
                guard let input = try nextReaderSample(request, generation: generation, after: &lastRead,
                                                       connection: connection, until: cutoff) else { break }
                let candidate = input.candidate
                let sample = candidate.sample
                let luma = PreviewMotionGrid(display: input.display)?.luminance(input.frame, display: input.display)
                let clock = ProcessInfo.processInfo
                let quiet = try luma.map {
                    try window.observe(sample, luma: $0, request: request, now: clock.systemUptime)
                } ?? false
                if luma == nil { window = PreviewReadingWindow() }
                if sample.firstPacket < request.earliestFirstPacket - PreviewReadingPair.span { continue }
                let frame = try decodedTapPixels(candidate, generation: generation, context: context)
                let pixels = try frame.fingerprint()
                let now = clock.systemUptime
                let stable = try pair.consider(sample, pixels: pixels, request: request, now: now)
                guard stable != nil || (quiet && now - sample.completed < 0.13) else { continue }
                let facts = stable ?? window.receipt(hash: pixels.hash)
                let times = stable == nil ? window.times : pair.times
                var pin = candidate.pin
                pin.tapReference = PreviewTapReference(request: request, sample: sample, pixels: pixels)
                return (pin, try jsonData(["selected": jsonObject(JSONEncoder().encode(sample)),
                    "completed": times, "stability": facts, "decision": now]))
            } catch PreviewSampleInterruption.reducedResolution {
                pair.interrupt()
                window = PreviewReadingWindow()
            }
        }
        throw PreviewSampleClient.unavailable
    }
}

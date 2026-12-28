import Foundation
import IPhoneUseRunnerSupport
import Network

/// Local to one read request and decoder. Sparse luminance selects when to
/// sample, never a control, an input guard, or a general stability verdict.
struct PreviewReadingWindow {
    static let algorithm = "apple-preview-reader-motion-v1"
    private var last: PreviewFrameDescriptor?
    private var previous: [UInt8] = []
    private var consecutive = 0
    private var since: Double?
    private(set) var times: [Double] = []

    mutating func observe(_ sample: PreviewFrameDescriptor, luma: [UInt8],
                          request: PreviewTapRequest, now: Double) throws -> Bool {
        guard request.readerPair == true, request.validFloor, request.kind == .swipe, !luma.isEmpty,
              sample.firstPacket > request.release, sample.completed >= sample.firstPacket,
              sample.completed <= now, sample.rotation == request.rotation,
              sample.observationGeometry?.isEmpty == false else { throw PreviewSampleClient.unavailable }
        if let last {
            guard sample.succeeds(last), last.decoderOrientationEpoch == sample.decoderOrientationEpoch
            else { throw PreviewSampleClient.unavailable }
            if sample.completed - last.completed > 0.30 || previous.count != luma.count { self = Self() }
        }
        if !previous.isEmpty, Self.quiet(previous, luma) {
            consecutive += 1
            if since == nil { since = sample.firstPacket }
        } else {
            consecutive = 0
            since = nil
        }
        previous = luma
        last = sample
        times.append(sample.completed)
        guard let since, consecutive >= 3, sample.completed - since >= 0.068,
              sample.firstPacket >= request.earliestFirstPacket else { return false }
        return now - sample.completed < 0.13
    }

    private static func quiet(_ prior: [UInt8], _ fresh: [UInt8]) -> Bool {
        var changed = 0
        for index in fresh.indices where abs(Int(fresh[index]) - Int(prior[index])) > 16 {
            changed += 1
            if changed * 1000 >= 9 * fresh.count { return false }
        }
        return true
    }

    func receipt(hash: String) -> [String: Any] {
        ["algorithm": Self.algorithm, "stable": false, "reason": "quiet_reading", "frameHash": hash,
         "samples": times.count, "consecutiveFrames": consecutive, "automaticReplayAllowed": false]
    }

    static func qualifies(_ facts: [String: Any], count: Int) -> Bool {
        facts["algorithm"] as? String == algorithm && facts["reason"] as? String == "quiet_reading"
            && facts["stable"] as? Bool == false && (facts["consecutiveFrames"] as? Int ?? 0) >= 3
            && count >= 4 && facts["samples"] as? Int == count && facts["frameHash"] is String
    }
}

extension NativePreview {
    struct ReaderSample {
        let candidate: Candidate
        let frame: NativeVideoSnapshot.Frame
        let display: NativeDisplay
    }

    func nextReaderSample(_ request: PreviewTapRequest, generation expected: String, after last: inout Double,
                          connection: NWConnection, until deadline: Double) throws -> ReaderSample? {
        try frameEvents.wait(until: deadline) { _ in
            try queue.sync {
                guard !closed, error == nil, generation == expected, connections[ObjectIdentifier(connection)] != nil,
                      let display, let receiver, receiver.health()["healthy"] as? Bool == true else {
                    throw PreviewSampleClient.unavailable
                }
                guard let frame = receiver.snapshots?.previewFrame(includeReducedResolution: true),
                      let candidate = try tapCandidate(frame, display: display, request: request, after: &last,
                                                       now: ProcessInfo.processInfo.systemUptime) else { return nil }
                return ReaderSample(candidate: candidate, frame: frame, display: display)
            }
        }
    }
}

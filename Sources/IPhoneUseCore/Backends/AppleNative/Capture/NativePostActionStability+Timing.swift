import Foundation

extension NativePostActionStability {
    enum Policy {
        case conventional, adjacentTap, previewWindow

        var budget: TimeInterval { self != .conventional ? 1.5 : timeout }
        var frames: Int { self != .conventional ? 2 : requiredFrames }
        var minimum: TimeInterval { self != .conventional ? 0 : minimumDuration }
        var span: TimeInterval {
            switch self {
            case .conventional: stableDuration
            case .adjacentTap: 0
            case .previewWindow: 0.1
            }
        }
        var algorithm: String {
            switch self {
            case .conventional: "apple-png-yiq-local-readiness-v2"
            case .adjacentTap: "apple-png-adjacent-pair-v1"
            case .previewWindow: "apple-preview-continuous-100ms-v2"
            }
        }
    }

    struct DecodedFrameClock {
        var lastSequence: Int?
        var lastTime: Double?
        var continuousSince: Double?, firstTime: Double?

        func hasCoverage(at now: Double, span: Double, continuous: Bool = true) -> Bool {
            guard let lastTime, let start = continuous ? continuousSince : firstTime else { return false }
            return lastTime - start >= span && now - lastTime < span
        }

        mutating func advance(_ frame: CapturedObservation, now: Double, span: Double) throws
            -> (time: Double, continuous: Bool) {
            guard let time = frame.metadata["previewFrameCompletedUptime"] as? Double, time.isFinite, time <= now,
                let sequence = frame.metadata["previewFrameSequence"] as? Int, sequence > 0
            else { throw IPhoneUseError("invalid_action_frame", "Missing decoded frame timing or sequence") }
            let continuous = lastSequence == sequence - 1 && lastTime.map { time > $0 && time - $0 < span } == true
            if firstTime == nil { firstTime = time }
            if !continuous { continuousSince = time }
            lastSequence = sequence
            lastTime = time
            return (time, continuous)
        }
    }
}

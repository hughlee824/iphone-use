import Foundation
import IPhoneUseRunnerSupport

extension FrameFingerprint {
    // Observation hint only. Never use this comparison to grant an input or infer its effect.
    func hasTransitioned(to current: FrameFingerprint) -> Bool {
        guard hash != current.hash, width == current.width, height == current.height else { return false }
        let comparison = FrameComparison(reference: self, current: current)
        return Double(comparison.changedPixels) / Double(width * height) > ScreenGuard.Policy().maxScreenChange
    }
}

extension NativePostActionStability {
    enum Policy {
        case conventional, adjacentTap, adjacentScroll, adjacentLaunch, previewWindow

        static func native(for kind: String?, adaptive: Bool) -> Self {
            switch kind {
            case "tap": .adjacentTap
            case "swipe" where adaptive: .adjacentScroll
            case "open" where adaptive: .adjacentLaunch
            default: .conventional
            }
        }

        var budget: TimeInterval { self != .conventional ? 1.5 : timeout }
        // The sampler can start a native call for 1.5 s. A slow final PNG already in
        // flight can still complete the matching pair. No further call or sleep is added.
        func completionBudget(reading: Bool) -> TimeInterval {
            switch self {
            case .adjacentLaunch, .adjacentScroll: 2.1
            case .previewWindow where reading: 2.1
            default: budget
            }
        }

        var frames: Int { self != .conventional ? 2 : requiredFrames }
        var minimum: TimeInterval {
            if self == .adjacentScroll { return 0.32 }
            if self == .adjacentLaunch { return 0.4 }
            return self != .conventional ? 0 : minimumDuration
        }
        var span: TimeInterval {
            switch self {
            case .conventional: stableDuration
            case .adjacentTap: 0
            case .previewWindow, .adjacentScroll, .adjacentLaunch: 0.1
            }
        }
        var algorithm: String {
            switch self {
            case .conventional: "apple-png-yiq-local-readiness-v3"
            case .adjacentTap: "apple-png-adjacent-pair-v1"
            case .adjacentScroll: "apple-png-scroll-pair-v1"
            case .adjacentLaunch: "apple-png-launch-pair-v1"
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

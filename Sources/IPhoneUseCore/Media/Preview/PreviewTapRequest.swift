import Foundation
import IPhoneUseRunnerSupport

enum PreviewActionKind: String, Codable {
    case tap, swipe, keyboard, home, doubleTap = "double-tap", longPress = "long-press", pinch

    var waitsForTransition: Bool {
        switch self {
        case .tap, .doubleTap, .longPress, .home: true
        case .swipe, .pinch, .keyboard: false
        }
    }
}

struct PreparedActionPreview {
    let frame: PreparedPreviewFrame
    let rotation: String
    let kind: PreviewActionKind
    let protectedBounds: [ScreenRect]
    var homeGuardLease: String?
    var demand = AXDemand.full
    var readingLease: String?
    var taskNavigationReceipt = false
    var taskReading = false

    func configure(_ request: inout PreviewTapRequest, adaptive: Bool) {
        if request.reading == true, taskReading || readingLease != nil, request.context.keyboardCount == 0 {
            request.readerPair = true
        }
        if adaptive, taskNavigationReceipt, kind == .tap, demand == .receipt, request.ignoring == nil {
            request.navigationReceipt = true
        }
    }
}

struct PreviewTapRequest: Codable {
    static let tapFloor: Double = 0.400

    // Optional on the wire for older capture clients, which only sent ordinary taps.
    let kind: PreviewActionKind?
    let homeGuardID: UUID?
    let motionBaselineBefore: Double?
    let protectedBounds: [ScreenRect]?
    // Optional on the wire. A reading scroll needs time for momentum before selecting a frame.
    var reading: Bool?
    var readerPair: Bool?
    var navigationReceipt: Bool?
    var searchReceipt: Bool?
    var resultSurface: Bool?
    let release: Double
    let earliestFirstPacket: Double
    let rotation: String
    let context: ScreenContext
    let ignoring: ScreenRect?

    static func homeReleased(_ result: [String: Any]?) -> Bool {
        result?["transportStatus"] as? String == "sent" && result?["button"] as? String == "home"
            && result?["buttonReleaseQueued"] as? Bool == true
    }

    init?(actionResult: [String: Any]?, rotation: String, context: ScreenContext, ignoring: ScreenRect?,
          kind: PreviewActionKind = .tap, protectedBounds: [ScreenRect]? = nil, reading: Bool = false) {
        let released = kind == .home ? Self.homeReleased(actionResult) : actionResult?["contactReleaseQueued"] as? Bool
        guard kind != .keyboard, released == true,
            actionResult?["transportStatus"] == nil || actionResult?["transportStatus"] as? String == "sent",
            let release = actionResult?["hostCompletedUptime"] as? Double, release.isFinite, release > 0 else {
            return nil
        }
        if kind == .home {
            guard let value = actionResult?["homeBaselineID"] as? String,
                let id = UUID(uuidString: value) else { return nil }
            homeGuardID = id
        } else {
            guard let check = (actionResult?["preInputChecks"] as? [[String: Any]])?.last,
                check["stage"] as? String == "before_input", check["inTime"] as? Bool == true,
                (check["screenGuard"] as? [String: Any])?["accepted"] as? Bool == true,
                let source = check["captureSource"] as? String,
                ["preview_decoded_frame", "coredevice_screenshot", "instruments_screenshot"].contains(source)
            else { return nil }
            homeGuardID = nil
        }
        self.kind = kind
        self.protectedBounds = protectedBounds
        motionBaselineBefore = (actionResult?["hostStartedUptime"] as? Double).flatMap {
            $0.isFinite && $0 > 0 && $0 < release ? $0 : nil
        }
        self.release = release
        self.reading = kind == .swipe && reading ? true : nil
        earliestFirstPacket = Self.floor(kind, reading: self.reading, release: release)
        self.rotation = rotation
        self.context = context
        self.ignoring = ignoring
    }

    // Keyboard preparation has no finger release. Start a new window after registration.
    init?(keyboardAt start: Double, binding: PreviewObservationBinding, ignoring: ScreenRect?,
          sourceContext: ScreenContext? = nil, resultSurface: Bool = false) {
        guard start.isFinite, start > 0, let context = binding.context, context.valid,
            let rotation = binding.rotation, ["rot0", "rot90", "rot180", "rot270"].contains(rotation)
        else { return nil }
        kind = .keyboard
        homeGuardID = nil
        motionBaselineBefore = nil
        protectedBounds = nil
        release = start
        // A submitted search can leave the old suggestion list motionless
        // for the first few samples. Use the navigation window for its destination.
        if resultSurface {
            self.resultSurface = true
            searchReceipt = true
        }
        earliestFirstPacket = resultSurface ? start + Self.tapFloor : start
        self.rotation = rotation
        self.context = context
        self.ignoring = sourceContext?.matches(context) == false ? nil : ignoring
    }

    var validFloor: Bool {
        (kind == .home) == (homeGuardID != nil)
            && (navigationReceipt == nil || (navigationReceipt == true && kind == .tap && ignoring == nil))
            && (reading == nil || (kind == .swipe && reading == true))
            && (readerPair == nil || (reading == true && readerPair == true && context.keyboardCount == 0))
            && (resultSurface == nil || (resultSurface == true && searchReceipt == true
                && kind == .keyboard && ignoring == nil))
            && earliestFirstPacket == Self.floor(resultSurface == true ? .tap : kind ?? .tap,
                                                reading: reading, release: release)
    }

    // A navigation receipt supplies the next observation. Once the
    // sampler has had an entire post-transition window, it may return
    // moving evidence earlier. This never turns motion into stability.
    func candidateDeadline(started: Double, cutoff: Double, hasFrame: Bool, times: [Double] = []) -> Double {
        // A submitted search can switch to a fresh native observation
        // even when an early transition packet was followed by silence.
        if searchReceipt == true, kind == .keyboard, ignoring == nil, validFloor {
            return min(cutoff, started + TaskNavigationFallback.firstFrameBudget)
        }
        guard navigationReceipt == true, validFloor else { return cutoff }
        if !hasFrame { return min(cutoff, started + TaskNavigationFallback.firstFrameBudget) }
        // Capture starts at release. Early packets are useful for detecting
        // motion, but neither count towards nor invalidate the later window.
        let eligible = times.drop(while: { $0 < earliestFirstPacket })
        guard eligible.count >= 3, let first = eligible.first, let last = eligible.last,
              first >= earliestFirstPacket, last - first >= NativePostActionStability.Policy.previewWindow.span
        else { return cutoff }
        return min(cutoff, started + TaskNavigationFallback.firstFrameBudget)
    }

    private static func floor(_ kind: PreviewActionKind, reading: Bool?, release: Double) -> Double {
        if reading == true { return release + 0.32 }
        return kind.waitsForTransition ? release + tapFloor : release
    }

    // Only observation may use this region; input guards keep their original pixels.
    func regionForObservation(lookup: (Double) -> ScreenRect?) -> ScreenRect? {
        guard kind != .home, ignoring == nil,
            let start = motionBaselineBefore, start.isFinite, start > 0, start < release,
            let protectedBounds, !protectedBounds.isEmpty,
            protectedBounds.allSatisfy({ $0.valid && context.screen.cgRect.contains($0.cgRect) }),
            let region = lookup(start), region.valid, context.screen.cgRect.contains(region.cgRect),
            !protectedBounds.contains(where: { $0.cgRect.intersects(region.cgRect) }) else { return nil }
        return region
    }
}

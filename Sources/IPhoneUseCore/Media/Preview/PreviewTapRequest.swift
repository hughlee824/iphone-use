import Foundation
import IPhoneUseRunnerSupport

enum PreviewActionKind: String, Codable {
    case tap, swipe
}

struct PreparedActionPreview {
    let frame: PreparedPreviewFrame
    let rotation: String
    let kind: PreviewActionKind
    let protectedBounds: [ScreenRect]
}

struct PreviewTapRequest: Codable {
    private static let tapFloor: Double = 0.400

    // Optional on the wire for older capture clients, which only sent ordinary taps.
    let kind: PreviewActionKind?
    let motionBaselineBefore: Double?
    let protectedBounds: [ScreenRect]?
    let release: Double
    let earliestFirstPacket: Double
    let rotation: String
    let context: ScreenContext
    let ignoring: ScreenRect?

    init?(actionResult: [String: Any]?, rotation: String, context: ScreenContext, ignoring: ScreenRect?,
          kind: PreviewActionKind = .tap, protectedBounds: [ScreenRect]? = nil) {
        guard actionResult?["contactReleaseQueued"] as? Bool == true,
            let release = actionResult?["hostCompletedUptime"] as? Double, release.isFinite,
            let check = (actionResult?["preInputChecks"] as? [[String: Any]])?.last,
            check["stage"] as? String == "before_input", check["inTime"] as? Bool == true,
            (check["screenGuard"] as? [String: Any])?["accepted"] as? Bool == true else { return nil }
        guard let source = check["captureSource"] as? String,
            ["preview_decoded_frame", "coredevice_screenshot", "instruments_screenshot"].contains(source)
        else { return nil }
        self.kind = kind
        self.protectedBounds = protectedBounds
        motionBaselineBefore = (actionResult?["hostStartedUptime"] as? Double).flatMap {
            $0.isFinite && $0 > 0 && $0 < release ? $0 : nil
        }
        self.release = release
        earliestFirstPacket = kind == .swipe ? release : release + Self.tapFloor
        self.rotation = rotation
        self.context = context
        self.ignoring = ignoring
    }

    var validFloor: Bool {
        earliestFirstPacket == (kind == .swipe ? release : release + Self.tapFloor)
    }

    // Only observation may use this region; input guards keep their original pixels.
    func regionForObservation(lookup: (Double) -> ScreenRect?) -> ScreenRect? {
        guard ignoring == nil, let start = motionBaselineBefore, start.isFinite, start > 0, start < release,
            let protectedBounds, !protectedBounds.isEmpty,
            protectedBounds.allSatisfy({ $0.valid && context.screen.cgRect.contains($0.cgRect) }),
            let region = lookup(start), region.valid, context.screen.cgRect.contains(region.cgRect),
            !protectedBounds.contains(where: { $0.cgRect.intersects(region.cgRect) }) else { return nil }
        return region
    }
}

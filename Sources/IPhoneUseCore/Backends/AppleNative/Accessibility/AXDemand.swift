import Foundation
import IPhoneUseRunnerSupport

/// Only observations produced as a side effect of a command can request a cheaper projection.
/// Explicit observe, batches that depend on visibility, and every input guard default to full.
enum AXDemand: String {
    case full, receipt, reading, navigation
    // Inspect-only. A delegated visual choice can start with the image
    // and the application/overlay hierarchy, without executable references.
    case visualReview = "visual_review"

    static func afterGesture(_ action: DeviceAction, gesture: CoordinateGesture?,
                             requireFull: Bool) -> Self {
        guard !requireFull else { return .full }
        guard action.kind == "swipe", action.usesDefaultSwipeMotion, let gesture, let end = gesture.end,
              action.protectedReferences.isEmpty, !action.explicitRegionGuard, !action.explicitGlobalGuard,
              action.ignoredScreenRect == nil, action.dynamicRects == nil else { return .receipt }
        let distance = abs(end.y - gesture.start.y)
        return distance >= 80 && abs(end.x - gesture.start.x) <= distance / 4 ? .reading : .receipt
    }
}

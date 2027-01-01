import Foundation
import IPhoneUseRunnerSupport

/// Command receipts and internal task reads can request a smaller projection.
/// Explicit observe and batches that depend on visibility default to full.
enum AXDemand: String {
    case full, receipt, reading, navigation
    // Inspect-only. A delegated visual choice can start with the image
    // and the application/overlay hierarchy, without executable references.
    case visualReview = "visual_review"
    // A new image and structural context for a coordinate, never an AX reference.
    case visualPoint = "visual_point"

    static func afterGesture(_ action: DeviceAction, gesture: GestureGeometry?,
                             requireFull: Bool) -> Self {
        guard !requireFull else { return .full }
        guard action.kind == "swipe", action.defaultGesture, let gesture, let end = gesture.end else {
            return .receipt
        }
        let distance = abs(end.y - gesture.start.y)
        return distance >= 80 && abs(end.x - gesture.start.x) <= distance / 4 ? .reading : .receipt
    }
}

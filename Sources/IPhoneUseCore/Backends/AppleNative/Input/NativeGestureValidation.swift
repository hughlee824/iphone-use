import Foundation
import IPhoneUseRunnerSupport

extension DeviceAction {
    var isNativeGesture: Bool {
        ["tap", "double-tap", "long-press", "pinch", "swipe"].contains(kind)
    }

    // Only gestures with an explicit comparison can reuse idle pixels.
    // A focus tap checks display ownership without sampling an image.
    var allowsIdlePreviewGuard: Bool { isNativeGesture && requestsImageComparison }
}

/// A requested threshold applies to the area the caller named. Do not
/// silently add the other threshold or infer exceptions from screen content.
struct NativeGestureValidation {
    private let global: Bool
    private let region: Bool
    private let swipe: Bool

    init(action: DeviceAction) {
        global = action.explicitGlobalGuard
        region = action.explicitRegionGuard || !action.protectedReferences.isEmpty
        swipe = action.kind == "swipe"
    }

    func apply(to check: inout ScreenGuard.Check) {
        guard check.dynamicMatches == nil else { return }
        check.diagnosticOnlyGlobal = !global
        if !region {
            check.diagnosticOnlyRegions = Array(check.regionChanges.indices)
        } else if swipe {
            // The public region option refers to touch-down, not the corridor.
            check.diagnosticOnlyRegions = [1]
        }
    }
}

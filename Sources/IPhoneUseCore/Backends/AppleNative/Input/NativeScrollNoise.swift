import Foundation
import IPhoneUseRunnerSupport

// A separate corroboration rule for ordinary reading motion. Do not alter raw guard scores.
enum NativeScrollNoise {
    static func reading(_ capture: CapturedObservation, at point: CGPoint) -> Bool {
        let metadata = capture.metadata
        guard metadata["backend"] as? String == "apple-native", metadata["axStatus"] as? String == "available",
              metadata["axScope"] as? String == "application", metadata["sourceTruncated"] as? Bool == false,
              let collection = metadata["axCollection"] as? [String: Any],
              collection["visibilityCoverage"] as? String == "semantic_candidates",
              collection["unknownVisibilityCandidateCount"] as? Int == 0,
              let cleanup = metadata["axCleanup"] as? [String: Any],
              let lease = cleanup["connectionLease"] as? [String: Any], lease["state"] as? String == "current"
        else { return false }
        var scroll = false, text = 0
        for node in capture.nodes {
            let attributes = node.attributes
            guard attributes["keyboardFocus"] as? Bool != true,
                  attributes["candidateVisibilityUnknown"] as? Bool != true,
                  !["alert", "dialog", "sheet", "menu", "keyboard", "popover", "key"].contains(node.role)
            else { return false }
            let box = PresentedAX.rect(attributes["frame"])
            if node.isControlForListFields
                || ["link", "slider", "picker", "stepper", "toggle"].contains(node.role) {
                guard let box, !box.insetBy(dx: -12, dy: -12).contains(point) else { return false }
            }
            if node.role == "scroll_view", box?.contains(point) == true { scroll = true }
            if node.role == "text", attributes["visible"] as? Bool == true, !node.label.isEmpty { text += 1 }
        }
        return scroll && text >= 2
    }

    static func defaultSwipe(_ action: DeviceAction, _ gesture: CoordinateGesture) -> Bool {
        action.kind == "swipe" && action.usesDefaultSwipeMotion
            && !action.explicitGlobalGuard && !action.explicitRegionGuard
            && action.ignoredScreenRect == nil && action.dynamicRects == nil && action.protectedReferences.isEmpty
            && gesture.screenGuard.context.keyboardCount == 0
            && gesture.motion?.pressDuration == 0 && gesture.motion?.holdDuration == 0
    }

    static func eligible(_ action: DeviceAction, _ gesture: CoordinateGesture) -> Bool {
        let screen = gesture.screenGuard.context
        guard defaultSwipe(action, gesture),
              let end = gesture.end, abs(end.x - gesture.start.x) <= 1, abs(end.y - gesture.start.y) >= 160
        else { return false }
        let interior = screen.scope.cgRect.insetBy(dx: 48, dy: 64)
        return interior.contains(gesture.start) && interior.contains(end)
    }

    static func matches(_ check: ScreenGuard.Check, _ baseline: ScreenGuard, _ image: ScreenImage) -> Bool {
        guard baseline.regions.count == 2, baseline.ignoredRect == nil, check.regionChanges.count == 2,
              check.screenChange <= 0.02, check.regionChanges[1] <= 0.05,
              check.regionChanges[0] > 0, check.regionChanges[0] <= 0.01 else { return false }
        let region = baseline.regions[0], side = ScreenGuard.regionSide
        guard let current = try? image.rgb(rect: region.rect, screen: baseline.context.screen,
                                           columns: side, rows: side) else { return false }
        return lowAmplitude(region.rgb, current)
    }

    static func lowAmplitude(_ before: Data, _ after: Data) -> Bool {
        guard before.count == ScreenGuard.regionSide * ScreenGuard.regionSide * 3,
              before.count == after.count else { return false }
        return zip(before, after).allSatisfy { abs(Int($0.0) - Int($0.1)) <= 12 }
    }
}

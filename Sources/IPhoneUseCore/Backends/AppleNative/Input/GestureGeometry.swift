import Foundation
import IPhoneUseRunnerSupport

/// Device geometry comes from the active observation. A caller may separately
/// request an image comparison. Unconditional gestures need no pixel baseline.
struct GestureGeometry {
    let context: ScreenContext
    let start: CGPoint
    let end: CGPoint?
    let motion: SwipeMotion?
    let pinch: PinchMotion?
    let regions: [ScreenRect]
    let pixelWidth: Int
    let pixelHeight: Int

    init(_ gesture: CoordinateGesture) {
        let pixels = gesture.screenGuard
        context = pixels.context
        start = gesture.start
        end = gesture.end
        motion = gesture.motion
        pinch = gesture.pinch
        regions = pixels.regions.map(\.rect)
        pixelWidth = pixels.pixelWidth
        pixelHeight = pixels.pixelHeight
    }

    init(action: DeviceAction, source: CapturedObservation, context: ScreenContext,
         start: CGPoint, end: CGPoint?, regions: [ScreenRect]) throws {
        if let width = source.metadata["screenshotWidth"] as? Int,
           let height = source.metadata["screenshotHeight"] as? Int {
            if end != nil { try ScreenImage.validateMapping(width: width, height: height, to: context.screen) }
            pixelWidth = width
            pixelHeight = height
        } else {
            let image = try ScreenImage(png: source.screenshot)
            try image.validateMapping(to: context.screen)
            pixelWidth = image.image.width
            pixelHeight = image.image.height
        }
        self.context = context
        self.start = start
        self.end = end
        self.regions = regions
        pinch = action.pinchMotion
        if let end, action.usesDefaultSwipeMotion {
            motion = NativeSwipePlan.defaultMotion(from: start, to: end, screen: context.screen,
                                                   width: pixelWidth, height: pixelHeight)
        } else {
            motion = action.swipeMotion
        }
    }

    func isReadingMotion(_ action: DeviceAction) -> Bool {
        let screen = self.context
        guard action.kind == "swipe", action.defaultGesture, screen.keyboardCount == 0,
              self.motion?.pressDuration == 0, self.motion?.holdDuration == 0,
              let end = self.end, abs(end.x - self.start.x) <= 1, abs(end.y - self.start.y) >= 160
        else { return false }
        let interior = screen.scope.cgRect.insetBy(dx: 48, dy: 64)
        return interior.contains(self.start) && interior.contains(end)
    }
}

extension DeviceAction {
    var requestsImageComparison: Bool {
        explicitGlobalGuard || explicitRegionGuard || !protectedReferences.isEmpty ||
            dynamicRects != nil || ignoredScreenRect != nil || textRegion != nil || caretRegion != nil
    }

    var defaultGesture: Bool {
        (kind == "tap" || usesDefaultSwipeMotion) && !requestsImageComparison
    }
}

import Foundation
import IPhoneUseRunnerSupport

extension DeviceAction {
    var isNativeCoordinateGesture: Bool {
        coordinate && ["tap", "double-tap", "long-press", "pinch", "swipe"].contains(kind)
    }

    // A targeted type can tap an editor before typing. Field/caret and clipboard guards
    // still require fresh frames. An already focused editor bypasses pixel acquisition.
    var allowsIdlePreviewGuard: Bool {
        isNativeCoordinateGesture
            || (kind == "type" && reference.node != nil && textRegion == nil)
    }
}

// Selected only by the native coordinate-input caller, after validating the complete gesture.
// Preserve actual pixel measurements; change which measurements can reject this action.
struct NativeGestureValidation {
    private let readingScroll: Bool
    private let gallery: NativeGallerySurface?
    private let diagnosticGlobal: Bool
    private let diagnosticRegions: [Int]
    private let tapPoint: CGPoint?
    private let tapSource: CapturedObservation?
    private let observationID: String
    private let confirmButton: ((CGPoint) -> Bool)?

    init(action: DeviceAction, gesture: CoordinateGesture, tapSource: CapturedObservation? = nil,
         verifiedReading: Bool = false,
         gallery: NativeGallerySurface? = nil,
         confirmButton: ((CGPoint) -> Bool)? = nil) throws {
        guard action.isNativeCoordinateGesture else {
            throw ScreenGuard.Failure.invalidGuard
        }
        try gesture.validate(kind: action.kind)
        readingScroll = verifiedReading && NativeScrollNoise.eligible(action, gesture)
        self.gallery = action.kind == "swipe" && !action.explicitRegionGuard && !action.explicitGlobalGuard
            ? gallery : nil
        diagnosticGlobal = !action.explicitGlobalGuard
        // Region 0 is the touch-down neighborhood. Region 1 is the swipe corridor.
        // A reading surface can supply independent corroboration for touch-down.
        diagnosticRegions = action.kind == "swipe" ? [1] : []
        tapPoint = action.kind == "tap" && diagnosticGlobal && action.ignoredScreenRect == nil
            && action.dynamicRects == nil && action.protectedReferences.isEmpty
            && !action.explicitRegionGuard ? gesture.start : nil
        self.tapSource = tapSource
        observationID = action.reference.observation
        self.confirmButton = confirmButton
    }

    func apply(to check: inout ScreenGuard.Check, baseline: ScreenGuard, image: ScreenImage) {
        guard check.dynamicMatches == nil else { return }
        check.diagnosticOnlyGlobal = diagnosticGlobal
        check.diagnosticOnlyRegions = diagnosticRegions
        if !check.accepted, (readingScroll && NativeScrollNoise.matches(check, baseline, image))
            || gallery?.matches(check, baseline, image) == true {
            check.diagnosticOnlyRegions.append(0)
            return
        }
        guard !check.accepted, let point = tapPoint, check.regionChanges.count == 1,
              baseline.regions.count == 1, baseline.ignoredRect == nil else { return }
        if let tapSource, let caret = try? NativeBoundCaretGuard.forTap(
            point, source: tapSource, observationID: observationID, baseline: baseline, current: image) {
            check.apply(.caret, caret: caret)
            return
        }
        // A slight displacement of an existing edge can be resolved by the same button.
        guard let confirmButton, check.regionChanges[0] <= 0.05,
            NativeTapEdge.matches(baseline.regions[0], image: image, screen: baseline.context.screen, point: point),
            confirmButton(point) else { return }
        check.diagnosticOnlyRegions = [0]
    }
}

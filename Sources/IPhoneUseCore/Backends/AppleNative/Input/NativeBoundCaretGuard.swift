import IPhoneUseRunnerSupport
import Foundation

// Bound to the original observation, never learned from a subsequent frame.
// Text input uses an explicit assertion by the Agent. The lateral edges never expand.
struct NativeBoundCaretGuard {
    let observationID: String
    let caret: ScreenRect
    let exclusion: ScreenRect
    let bounds: CGRect

    init(field: NativeTextFieldGuard, caret: ScreenRect, observationID: String) throws {
        let rect = try field.nativeRect(caret)
        guard rect.minX >= 0, rect.maxX <= Double(field.width),
            rect.minY >= 0, rect.maxY <= Double(field.height)
        else {
            throw IPhoneUseError("invalid_caret_region", "Caret must be inside the complete input field")
        }
        self.observationID = observationID
        self.caret = field.screenRect(rect)
        bounds = rect.insetBy(dx: 0, dy: -1).intersection(
            CGRect(x: 0, y: 0, width: field.width, height: field.height))
        exclusion = field.screenRect(bounds)
    }

}

extension ScreenGuard.Check {
    mutating func apply(_ match: NativeTextFieldGuard.Match, caret: NativeBoundCaretGuard?) {
        fieldPixelsMatch = match == .pixels
        fieldAppearanceMatch = match == .appearance
        fieldCaretMatch = match == .caret
        caretRect = caret?.caret
        caretExclusionRect = caret?.exclusion
        caretObservationID = caret?.observationID
    }
}

import IPhoneUseRunnerSupport
import Foundation

// Bound to the original observation, never learned from a subsequent frame.
// Text input uses an explicit assertion by the Agent. A default tap can use a
// unique caret in the original focused field. The lateral edges never expand.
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

    // Reuse the two gesture frames. Check the complete field for a changed selection,
    // then the original touch crop as well, since it can extend outside the field.
    static func forTap(_ point: CGPoint, source: CapturedObservation, observationID: String,
                       baseline: ScreenGuard, current: ScreenImage) throws -> Self? {
        let context = baseline.context
        guard let editor = NativeTextResponder(source, use: .focusedEditor),
              editor.field.cgRect.contains(point),
              let anchor = try NativeCaretGuard(png: source.screenshot, context: context,
                                                field: editor.field, allowsAdjacentText: true),
              baseline.regions.first?.rect.cgRect.intersects(anchor.caret.cgRect) == true else { return nil }
        let field = try NativeTextFieldGuard(png: source.screenshot, context: context, field: editor.field)
        let caret = try Self(field: field, caret: anchor.caret, observationID: observationID)
        let pixels = try current.rgb(rect: editor.field, screen: context.screen,
                                     columns: field.width, rows: field.height)
        guard field.appearance(field.source, pixels, ignoring: caret.bounds) else { return nil }
        let comparison = try field.screenComparisonImage(current, caret: caret, context: context)
        return try baseline.check(image: comparison, context: context).regionsAccepted ? caret : nil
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

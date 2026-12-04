import Foundation
import IPhoneUseRunnerSupport

// Readiness evidence only. The caller has already bound this pre-action region to the preview
// owner, display and generation. It is never used as an exclusion in the input screen guard.
struct PreviewExteriorStability {
    let region: ScreenRect
    let screen: ScreenRect
    private var anchor: FrameFingerprint?
    private var start = 0.0
    private var motionAtLastComparison = false
    private var revoked = false
    private(set) var duration = 0.0

    init?(region: ScreenRect, screen: ScreenRect) {
        guard region.valid, screen.valid, screen.cgRect.contains(region.cgRect),
            region.width * region.height <= screen.width * screen.height / 4 else { return nil }
        self.region = region
        self.screen = screen
    }

    mutating func record(
        frame: FrameFingerprint, time: Double, wholeAnchorHash: String?, wholeComparison: FrameComparison?
    ) {
        guard !revoked else { return }
        guard let anchor else { restart(with: frame, time: time); return }
        guard anchor.width == frame.width, anchor.height == frame.height else { revoked = true; return }
        let scaleX = Double(frame.width) / screen.width, scaleY = Double(frame.height) / screen.height
        let pixels = CGRect(x: (region.originX - screen.originX) * scaleX,
                            y: (region.originY - screen.originY) * scaleY,
                            width: region.width * scaleX, height: region.height * scaleY)
        let motionInside = wholeComparison?.changedBounds.map(pixels.contains) == true
        // A whole-frame comparison against this very anchor already checked all exterior pixels.
        // With different anchors that shortcut could miss cumulative drift below the per-pair tolerance.
        let exteriorKnown = wholeAnchorHash == anchor.hash && (wholeComparison?.equivalent == true || motionInside)
        if !exteriorKnown, let outside = anchor.changedBoundsOutside(pixels, comparedTo: frame) {
            // A change abutting the old region may be the video growing or moving. A broad
            // change elsewhere may be scrolling. Either revokes the learned region for this action.
            if outside.intersects(pixels.insetBy(dx: -1, dy: -1))
                || outside.width * outside.height > Double(frame.width * frame.height) / 4 {
                revoked = true
            }
            restart(with: frame, time: time)
            return
        }
        // If the movie just stopped, give the ordinary whole-frame window time to finish.
        motionAtLastComparison = motionInside
        duration = time - start
    }

    func ready(for span: Double) -> Bool { !revoked && motionAtLastComparison && duration >= span }

    private mutating func restart(with frame: FrameFingerprint, time: Double) {
        anchor = frame
        start = time
        duration = 0
        motionAtLastComparison = false
    }
}

import Foundation
import IPhoneUseRunnerSupport

// Hold the original oriented image only for an active input check. The fingerprint
// converts to sRGB, whereas a guard must sample both sides in the original color space.
struct NativeCaptureImage {
    let png: Data
    let fingerprint: FrameFingerprint
    let decodedInputImage: ScreenImage?

    init(png: Data, forInput: Bool) throws {
        self.png = png
        if forInput {
            let image = try ScreenImage(png: png)
            decodedInputImage = image
            fingerprint = try FrameFingerprint(orientedImage: image.image)
        } else {
            decodedInputImage = nil
            fingerprint = try FrameFingerprint(png: png)
        }
    }
}

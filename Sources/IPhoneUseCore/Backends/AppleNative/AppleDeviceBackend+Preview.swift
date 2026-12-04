import Foundation
import CoreGraphics
import ImageIO
import AppleNativeBridge

extension AppleDeviceBackend {
    func configureActionPreview(prewarm: Bool) {
        guard hid != nil else { return }
        tapWarmup = independentMedia.map { TapPreviewWarmup(media: $0, prewarm: prewarm) }
    }

    func showPreviewGesture(_ gesture: NativePreviewGesture) { independentMedia?.showPreviewGesture(gesture) }
    var previewGestureRotation: String? { nil }
    func startPreview(options: NativePreviewOptions = NativePreviewOptions()) throws -> [String: Any] {
        guard let independentMedia else {
            throw IPhoneUseError("backend_unavailable", "Device identity is unavailable")
        }
        let status = try independentMedia.startPreview(options: options)
        tapWarmup?.useExisting(status, explicitlyOpened: true)
        return status
    }
    func stopPreview() throws -> [String: Any] {
        try tapWarmup?.release(reason: "stopped")
        return try independentMedia?.stopPreview() ?? ["state": "stopped"]
    }
    func previewTick() -> Bool { false }
}

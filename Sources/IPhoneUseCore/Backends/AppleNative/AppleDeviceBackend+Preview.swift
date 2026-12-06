import Foundation
import CoreGraphics
import ImageIO
import AppleNativeBridge

extension AppleDeviceBackend {
    func configureActionPreview(prewarm: Bool, showViewer: Bool = false) {
        guard hid != nil else { return }
        tapWarmup = independentMedia.map { TapPreviewWarmup(media: $0, prewarm: prewarm, showViewer: showViewer) }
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
        let preview = try independentMedia?.stopPreview() ?? ["state": "stopped"]
        try tapWarmup?.viewer.confirmClosed(preview: preview)
        return preview
    }
    func previewTick() -> Bool { false }
}

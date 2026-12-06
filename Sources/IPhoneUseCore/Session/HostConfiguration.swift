import Foundation

struct HostConfiguration: Codable {
    let session: String
    let device: String
    let xctestrun: String
    let idleTimeoutSeconds: TimeInterval
    var backend: String?
    var nativeEndpointInventory: String?
    var modeSource: String?
    var startupPreviewPort: Int?
    var startupPreviewOptional: Bool?
    var prewarmPreview: Bool?
    var showPreviewViewer: Bool?
    var managedPreview: Bool?
    var startupHandoff: Bool?
    var notifyWhenReady: Bool?

    var managesRunnerPreview: Bool {
        backend != "apple-native" && prewarmPreview == true && (managedPreview ?? (startupPreviewPort == nil))
    }

    var modeSelection: ModeSelection {
        ModeSelection(
            mode: backend == "apple-native" ? .standard : .runner,
            source: modeSource ?? "legacy_session")
    }
}

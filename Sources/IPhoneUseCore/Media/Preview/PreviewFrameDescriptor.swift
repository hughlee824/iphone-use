import CoreImage
import Foundation
import Network

// Identifies the decoded buffer selected by the capture process.
struct PreviewFrameDescriptor: Codable {
    let firstPacket: Double
    let completed: Double
    let displayID: UInt64
    let nativeWidth: Int
    let nativeHeight: Int
    let rotation: String
    let scale: Double
    let uniqueID: String?
    let nativeRotation: String
    let pin: UUID
    let sequence: Int
    var observationGeometry: String?
    var decoderOrientationEpoch: Int?
}

extension NativePreview {
    // Called on the preview queue. Only the observation identity changes when the same viewer rotates.
    func observationGeometry(_ frame: NativeVideoSnapshot.Frame, display: NativeDisplay,
                             allowReducedResolution: Bool = false) -> String? {
        let sideways = ["rot90", "rot270"].contains(display.rotation)
        guard frame.displayRotation == nil || frame.displayRotation == display.rotation,
            let native = try? NativeSnapshotImage.validateGeometry(frame, display: display,
                allowReducedResolution: allowReducedResolution, allowScaledCanvas: true),
            native.width == Int(sideways ? display.pixelHeight : display.pixelWidth),
            native.height == Int(sideways ? display.pixelWidth : display.pixelHeight)
        else { return nil }
        return "\(observationGeometryEpoch):\(frame.observationGeometryEpoch):\(display.rotation)"
    }

    func observationState(_ target: String) -> [String: Any] {
        var state = facts()
        let query = URLComponents(string: "http://localhost" + target)?.queryItems
        if let geometry = query?.first(where: { $0.name == "idleTapGeometry" })?.value {
            if let frame = idleTapFrame(geometry: geometry) {
                state["observationGeometry"] = geometry
                state["idleTapSequence"] = frame.sequence
            }
            return state
        }
        if query?.contains(URLQueryItem(name: "observationGeometry", value: "1")) == true,
            let display, let frame = receiver?.snapshots?.previewFrame(includeReducedResolution: true),
            NativeVideoSnapshot.isFresh(frame, after: 0, now: ProcessInfo.processInfo.systemUptime) {
            if query?.contains(where: { $0.name == "inputDevice" }) != true || display.backlightOn {
                state["observationGeometry"] = observationGeometry(frame, display: display)
                state["observationContext"] = try? jsonObject(JSONEncoder().encode(display.context))
                state["observationRotation"] = display.rotation
            }
        }
        return state
    }

    func sendCurrentPin(_ connection: NWConnection) {
        guard !closed, !selectionPending, error == nil, let display, let receiver,
            receiver.health()["healthy"] as? Bool == true,
            let frame = receiver.snapshots?.previewFrame(includeReducedResolution: true),
            let oriented = try? Self.orientedImage(frame, bound: display), oriented.sourceScale == 1 else {
            send(connection, code: "503 Service Unavailable", type: "text/plain", data: Data()); return
        }
        let pin = PreviewPinnedFrame(binding: bindingGeneration, image: oriented.image, completed: frame.completedAt)
        pinnedFrame = pin
        let data = try? jsonData(["pin": pin.id.uuidString, "completed": frame.completedAt])
        send(connection, type: "application/json", data: data ?? Data())
    }
}

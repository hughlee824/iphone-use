import CoreImage
import Foundation
import Network

// The stability comparison and exported PNG share this immutable decoder buffer. A subsequent
// decoded frame never replaces the pixels behind an existing selection ID.
struct PreviewPinnedFrame {
    let id = UUID()
    let binding: Int
    let image: CIImage
    let completed: Double
    var tapReference: PreviewTapReference?

    func available(id: UUID?, binding: Int, now: Double) -> Bool {
        self.id == id && self.binding == binding && (0...2).contains(now - completed)
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])
    func png() -> Data? {
        Self.context.pngRepresentation(of: image, format: .RGBA8,
                                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }
}

extension NativePreview {
    func invalidatePreviewPins() {
        pinnedFrame = nil
        homeGuard = nil
        frameEvents.notify()
    }

    func sendPinnedFrame(_ connection: NWConnection, target: String) {
        let query = URLComponents(string: "http://localhost" + target)?.queryItems
        let id = query?.first(where: { $0.name == "id" })?.value.flatMap(UUID.init(uuidString:))
        guard !closed, !selectionPending, error == nil, receiver?.health()["healthy"] as? Bool == true,
            let frame = pinnedFrame, frame.available(id: id, binding: bindingGeneration,
                                                     now: ProcessInfo.processInfo.systemUptime) else {
            send(connection, code: "409 Conflict", type: "text/plain", data: Data()); return
        }
        selectionConnection = ObjectIdentifier(connection)
        encoderQueue.async { [self] in
            let png = frame.png()
            queue.async { [self] in
                selectionConnection = nil
                guard !closed, error == nil, pinnedFrame?.id == frame.id,
                    connections[ObjectIdentifier(connection)] != nil, receiver?.health()["healthy"] as? Bool == true,
                    frame.available(id: id, binding: bindingGeneration, now: ProcessInfo.processInfo.systemUptime),
                    let png, png.count <= 4 * 1024 * 1024 else {
                    send(connection, code: "409 Conflict", type: "text/plain", data: Data()); return
                }
                pinnedFrame = nil
                send(connection, type: "image/png", data: png,
                     headers: "X-Preview-Pin: \(frame.id.uuidString)\r\n")
            }
        }
    }
}

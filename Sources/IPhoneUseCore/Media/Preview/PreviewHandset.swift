import Foundation

/// The web and native renderers share a single model table. All drawing units are relative
/// to a 400-unit screen width, with the origin at the screen's upper left.
package struct PreviewHandset: Decodable {
    package let name: String
    package let size: CGSize
    package let rim: CGFloat
    package let radius: CGFloat
    package let notch: Bool
    package let cutout: CGRect
    package let corner: CGFloat
    package let shoulder: CGFloat
    package let camera: CGRect
    package let speaker: CGRect
    package let polished: Bool
    package let cameraKey: Bool

    package static let compareArtwork = NativePreviewPage.appearanceComparisonEnabled
    package static let models = (try? JSONDecoder().decode(
        [String: Self].self, from: Data(NativePreviewPage.drawnModelsJSON.utf8))) ?? [:]

    private struct Hardware: Decodable {
        let cutout: [CGFloat]
        let camera: [CGFloat]
        let speaker: [CGFloat]
    }

    package init(from decoder: Decoder) throws {
        var row = try decoder.unkeyedContainer()
        name = try row.decode(String.self)
        size = try CGSize(width: row.decode(CGFloat.self), height: row.decode(CGFloat.self))
        rim = try row.decode(CGFloat.self)
        radius = try row.decode(CGFloat.self)
        notch = try row.decode(String.self) == "notch"
        let hardware = try row.decode(Hardware.self)
        let opening = hardware.cutout, lens = hardware.camera, slot = hardware.speaker
        guard opening.count == 6, lens.count == 3, slot.count == 4 else {
            throw DecodingError.dataCorruptedError(in: row, debugDescription: "Invalid preview hardware geometry")
        }
        cutout = CGRect(x: opening[0], y: opening[1], width: opening[2], height: opening[3])
        corner = opening[4]
        shoulder = opening[5]
        camera = CGRect(x: lens[0] - lens[2] / 2, y: lens[1] - lens[2] / 2, width: lens[2], height: lens[2])
        speaker = CGRect(x: slot[0], y: slot[1], width: slot[2], height: slot[3])
        polished = try row.decode(String.self) == "polished"
        cameraKey = try row.decode(Bool.self)
    }
}

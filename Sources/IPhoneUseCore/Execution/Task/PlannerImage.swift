import Foundation
import ImageIO

/// Only the transport copy may be re-encoded. Keep the full pixel grid, the
/// original observation and all local analysis/evidence lossless.
struct PlannerImage {
    static let compressionThreshold = 512 * 1024
    let data: Data
    let format: String

    init(_ png: Data, compact: Bool) {
        if compact, let encoded = Self.compressed(png) {
            data = encoded
            format = "jpeg"
        } else {
            data = png
            format = "png"
        }
    }

    private static func compressed(_ png: Data) -> Data? {
        guard png.count >= compressionThreshold,
              let source = CGImageSourceCreateWithData(png as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.png", CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...6000).contains(width), (1...6000).contains(height), width * height <= 16_000_000,
              properties[kCGImagePropertyHasAlpha] as? Bool != true,
              (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1,
              let pixels = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let encoded = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(encoded, "public.jpeg" as CFString, 1, nil)
        else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary
        CGImageDestinationAddImage(writer, pixels, options)
        guard CGImageDestinationFinalize(writer), encoded.length > 0, encoded.length * 5 <= png.count * 4
        else { return nil }
        return encoded as Data
    }
}

/// A transport copy owns pixels only. Dropping a queued copy releases the
/// source immediately. The executor never waits for the encoder before acting.
final class PlannerAttachment {
    private static let encoder = DispatchQueue(label: "iphone-use.planner-image", qos: .userInitiated)
    private let ready = DispatchGroup()
    private var result: PlannerImage
    let sourceBytes: Int

    init(_ png: Data, compact: Bool) {
        sourceBytes = png.count
        result = PlannerImage(png, compact: false)
        if compact && png.count >= PlannerImage.compressionThreshold {
            ready.enter()
            Self.encoder.async { [weak self, ready] in
                defer { ready.leave() }
                guard let self else { return }
                result = PlannerImage(result.data, compact: true)
            }
        }
    }

    var encoded: PlannerImage {
        ready.wait()
        return result
    }
}

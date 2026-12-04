import CoreVideo
import Foundation
import IPhoneUseRunnerSupport

// Only the motion detector uses sparse luma samples. Stability comparisons still use full-resolution pixels.
struct PreviewMotionGrid {
    let columns: Int
    let rows: Int
    let nativeWidth: Int
    let nativeHeight: Int
    let tile: Int

    init?(display: NativeDisplay) {
        let sideways = ["rot90", "rot270"].contains(display.rotation)
        nativeWidth = Int(sideways ? display.pixelHeight : display.pixelWidth)
        nativeHeight = Int(sideways ? display.pixelWidth : display.pixelHeight)
        // Bound CPU and memory even for a large negotiated display.
        tile = max(1, Int(min(Double(max(nativeWidth, nativeHeight)), display.scale * 12).rounded(.up)),
                   (max(nativeWidth, nativeHeight) + 95) / 96)
        columns = (nativeWidth + tile - 1) / tile
        rows = (nativeHeight + tile - 1) / tile
        guard columns >= 2, rows >= 2 else { return nil }
    }

    func accepts(_ frame: NativeVideoSnapshot.Frame, display: NativeDisplay) -> Bool {
        guard !frame.image.isReducedResolution,
            let size = try? NativeSnapshotImage.validateGeometry(frame, display: display, allowScaledCanvas: true)
        else { return false }
        return size.width == nativeWidth && size.height == nativeHeight
    }

    func luminance(_ frame: NativeVideoSnapshot.Frame, display: NativeDisplay) -> [UInt8]? {
        guard accepts(frame, display: display) else { return nil }
        let buffer = frame.pixels
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let planar = CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let base = planar ? CVPixelBufferGetBaseAddressOfPlane(buffer, 0) : CVPixelBufferGetBaseAddress(buffer)
        guard let bytes = base?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let stride = planar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) : CVPixelBufferGetBytesPerRow(buffer)
        var samples = [UInt8]()
        samples.reserveCapacity(rows * columns * 9)
        for row in 0..<rows {
            for column in 0..<columns {
                for vertical in 0..<3 {
                    let line = min(nativeHeight - 1, row * tile + (2 * vertical + 1) * tile / 6) * stride
                    for horizontal in 0..<3 {
                        let pos = min(nativeWidth - 1, column * tile + (2 * horizontal + 1) * tile / 6)
                        if planar { samples.append(bytes[line + pos]) } else {
                            let offset = line + pos * 4
                            let luma = Int(bytes[offset]) + 2 * Int(bytes[offset + 1]) + Int(bytes[offset + 2])
                            samples.append(UInt8(luma >> 2))
                        }
                    }
                }
            }
        }
        return samples
    }

    // CGRect here has its origin at the top left of the native, unrotated pixel buffer.
    func screenRect(native rect: CGRect, display: NativeDisplay) -> ScreenRect? {
        let oriented: CGRect
        switch display.rotation {
        case "rot0": oriented = rect
        case "rot90":
            oriented = CGRect(x: CGFloat(nativeHeight) - rect.maxY, y: rect.minX,
                              width: rect.height, height: rect.width)
        case "rot180":
            oriented = CGRect(x: CGFloat(nativeWidth) - rect.maxX, y: CGFloat(nativeHeight) - rect.maxY,
                              width: rect.width, height: rect.height)
        case "rot270":
            oriented = CGRect(x: rect.minY, y: CGFloat(nativeWidth) - rect.maxX, width: rect.height, height: rect.width)
        default: return nil
        }
        let scale = display.scale
        return ScreenRect(CGRect(x: oriented.minX / scale, y: oriented.minY / scale,
                                 width: oriented.width / scale, height: oriented.height / scale))
    }
}

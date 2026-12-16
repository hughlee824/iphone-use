import Foundation
import IPhoneUseRunnerSupport

// ScreenGuard has already measured the changed fraction. Only inspect the small
// failed crop, from the very same decoded image, without taking another frame.
enum NativeTapEdge {
    static func matches(_ region: ScreenGuard.Region, image: ScreenImage, screen: ScreenRect,
                        point: CGPoint) -> Bool {
        let side = ScreenGuard.regionSide
        guard let current = try? image.rgb(rect: region.rect, screen: screen, columns: side, rows: side)
        else { return false }
        return matches(region.rgb, current, rect: image.sampledRect(region.rect, screen: screen), point: point)
    }

    static func matches(_ before: Data, _ after: Data, rect: ScreenRect, point: CGPoint) -> Bool {
        let side = ScreenGuard.regionSide
        guard before.count == side * side * 3, after.count == before.count, rect.cgRect.contains(point)
        else { return false }
        let old = [UInt8](before), new = [UInt8](after)
        let width = rect.width / Double(side), height = rect.height / Double(side)
        let protected = CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)
        var net = [0, 0, 0], total = [0, 0, 0]
        for index in old.indices {
            let delta = Int(new[index]) - Int(old[index])
            let excess = abs(delta) - ScreenGuard.pixelTolerance
            if excess <= 0 { continue }
            let column = index / 3 % side, row = index / 3 / side
            // A changed cell may overlap the hit area even when its center lies outside it.
            let cell = CGRect(x: rect.originX + Double(column) * width, y: rect.originY + Double(row) * height,
                              width: width, height: height)
            guard !cell.intersects(protected), column > 0, column < side - 1, row > 0, row < side - 1
            else { return false }
            func contrast(_ pixels: [UInt8]) -> Int {
                max(abs(Int(pixels[index - 3]) - Int(pixels[index + 3])),
                    abs(Int(pixels[index - 3 * side]) - Int(pixels[index + 3 * side])))
            }
            guard excess * 8 <= min(contrast(old), contrast(new)) else { return false }
            net[index % 3] += delta
            total[index % 3] += abs(delta)
        }
        // A slight displacement brightens one side and darkens the other.
        return total.contains { $0 > 0 } && net.indices.allSatisfy { abs(net[$0]) * 4 <= total[$0] }
    }
}

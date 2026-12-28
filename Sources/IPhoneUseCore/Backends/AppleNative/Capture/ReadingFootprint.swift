import Foundation
import IPhoneUseRunnerSupport

// A ranking hint from bytes single delivered frame. Does not change gesture validation.
// Region zero is the protected touch-down region. The swipe corridor remains diagnostic.
enum ReadingFootprint {
    static let side = ScreenGuard.regionSide

    static func sample(_ image: ScreenImage, screen: CGRect, at point: CGPoint) throws -> Data {
        let area = CoordinateGesture.actionRegions(start: point, end: nil, screen: screen)[0]
        return try image.rgb(rect: area, screen: ScreenRect(screen), columns: side, rows: side)
    }

    // A smooth, low-contrast patch is less sensitive to subpixel motion and video noise.
    // Count differing grid cells in RGB using the guard's tolerance, including each edge.
    static func cost(_ rgb: Data) -> Int {
        let bytes = [UInt8](rgb)
        guard bytes.count == side * side * 3 else { return Int.max }
        let tolerance = ScreenGuard.pixelTolerance
        func edge(_ offset: Int, _ adjacent: Int) -> Bool {
            abs(Int(bytes[offset]) - Int(bytes[adjacent])) > tolerance ||
            abs(Int(bytes[offset + 1]) - Int(bytes[adjacent + 1])) > tolerance ||
            abs(Int(bytes[offset + 2]) - Int(bytes[adjacent + 2])) > tolerance
        }
        var count = 0
        for cell in 0..<(side * side) {
            let offset = cell * 3
            if (cell % side > 0 && edge(offset, offset - 3))
                || (cell >= side && edge(offset, offset - 3 * side)) { count += 1 }
        }
        return count
    }

    static func rank(_ image: ScreenImage, screen: CGRect, swipeUp: Bool) throws -> [CGPoint] {
        guard screen.origin == .zero, screen.width >= 220, screen.height >= 450 else { return [] }
        try image.validateMapping(to: ScreenRect(screen))
        var hints: [(point: CGPoint, cost: Double)] = []
        for delta in [0, -2, 2, -4, 4, -6, -8, -10, -1, 1, -3, 3] {
            let fraction = swipeUp ? 72 + delta : 27 - delta
            for percent in [50, 46, 54, 42, 58] {
                let point = CGPoint(x: (screen.width * Double(percent) / 100).rounded(),
                                    y: (screen.height * Double(fraction) / 100).rounded())
                guard screen.insetBy(dx: 48, dy: 64).contains(point),
                      abs(screen.midX - point.x) <= screen.width * 0.09 else { continue }
                let score = cost(try sample(image, screen: screen, at: point))
                let bias = 0.33 * abs(point.y - screen.height * (swipeUp ? 0.72 : 0.27))
                    + 0.1 * abs(point.x - screen.midX)
                hints.append((point, Double(score) + bias))
            }
        }
        return hints.sorted { $0.cost < $1.cost }.map { $0.point }
    }
}

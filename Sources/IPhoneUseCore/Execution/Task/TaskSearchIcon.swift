import Foundation
import IPhoneUseRunnerSupport

/// Use one phone point per sample, independent of the screenshot's scale.
/// A hollow ring, its handle and twelve positions on the circumference must agree.
enum TaskSearchIcon {
    static func eligible(_ button: TaskElement, on screen: CGRect) -> Bool {
        let box = button.box
        return !button.disabled && button.role == "button" && button.label.isEmpty
            && (button.value ?? "").isEmpty && screen.contains(box)
            && (box.maxY < screen.height * 0.22 || box.minY > screen.height * 0.82)
            && (23...76).contains(box.width) && (23...76).contains(box.height)
            && (0.64...1.56).contains(box.width / box.height)
    }

    static func matches(_ image: ScreenImage, button: TaskElement, screen: ScreenRect) throws -> Bool {
        let columns = Int(button.box.width.rounded()), rows = Int(button.box.height.rounded())
        guard eligible(button, on: screen.cgRect) else { return false }
        let bytes = try image.rgb(rect: button.rect, screen: screen, columns: columns, rows: rows)
        guard bytes.count == columns * rows * 3 else { return false }
        func grey(_ index: Int) -> Int {
            (Int(bytes[index]) + Int(bytes[index + 1]) + Int(bytes[index + 2])) / 3
        }
        let background = grey(3 * (2 * columns + 2))
        var points = [CGPoint]()
        for row in 0..<rows {
            for column in 0..<columns where abs(grey((row * columns + column) * 3) - background) > 65 {
                points.append(CGPoint(x: column, y: row))
            }
        }
        return lens(points)
    }

    static func lens(_ points: [CGPoint]) -> Bool {
        let horizontal = points.map(\.x)
        let vertical = points.map(\.y)
        guard let left = horizontal.min(), let top = vertical.min(),
              let right = horizontal.max(), let bottom = vertical.max() else { return false }
        let width = right - left, height = bottom - top
        guard (12...30).contains(width), abs(width - height) < 3,
              (0.14...0.52).contains(CGFloat(points.count) / (width * height)) else { return false }
        let center = CGPoint(x: left + 0.42 * width, y: top + 0.42 * height)
        let low = top + height * 0.84, far = left + width * 0.84
        guard !points.contains(where: { hypot($0.x - center.x, $0.y - center.y) < 0.21 * width }),
              points.contains(where: { $0.x > far && $0.y > low }),
              !points.contains(where: { ($0.x > far && $0.y < top + 0.15 * height)
                || ($0.y > low && $0.x < left + 0.15 * width) }) else { return false }
        return (0..<12).allSatisfy { index in
            let angle = CGFloat(index) * .pi / 6
            let mark = CGPoint(x: center.x + width * 0.38 * cos(angle), y: center.y + height * 0.38 * sin(angle))
            return points.contains { abs($0.x - mark.x) < 2.5 && abs($0.y - mark.y) < 2.5 }
        }
    }
}

extension TaskPage {
    func iconEntry() throws -> TaskTarget? {
        guard !frame.hasKeys, !frame.elements.contains(where: \.focused) else { return nil }
        let entries = frame.elements.filter {
            TaskSearchIcon.eligible($0, on: frame.bounds) && frame.bounds.contains($0.center)
        }
        guard !entries.isEmpty else { return nil }
        let image = try ScreenImage(png: png())
        let matches = try entries.filter { try TaskSearchIcon.matches(image, button: $0, screen: frame.screen) }
        return try TaskTarget.one(matches.map { TaskTarget(point: $0.center, source: "search_icon", label: $0.label) })
    }
}

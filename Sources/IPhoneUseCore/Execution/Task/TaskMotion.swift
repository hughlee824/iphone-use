import Foundation
import IPhoneUseRunnerSupport

/// A horizontal contrast signature for each line in the document body. Shifting
/// rows finds scroll overlap even where a toolbar is pinned or text is clipped.
enum TaskMotion {
    static func edges(_ image: ScreenImage, screen: ScreenRect) throws -> [UInt64] {
        let height = min(900, Int(screen.height * 0.76))
        guard height >= 96, screen.width >= 130 else { return [] }
        let crop = CGRect(x: screen.width * 0.04, y: screen.height * 0.12,
                          width: screen.width * 0.92, height: screen.height * 0.76)
        let pixels = try image.rgb(rect: ScreenRect(crop), screen: screen, columns: 130, rows: height)
        var rows = [UInt64](repeating: 0, count: height)
        pixels.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for row in 0..<height {
                var mark: UInt64 = 0
                let base = row * 390 + 1
                for column in 0..<64 {
                    let pos = base + column * 6
                    mark = (mark << 1) | (abs(Int(raw[pos]) - Int(raw[pos + 6])) > 29 ? 1 : 0)
                }
                rows[row] = mark
            }
        }
        return rows
    }

    /// Identify textured areas which stayed put even if content in another
    /// part of the body is animated. Empty margins contribute no votes.
    static func stableRegions(_ before: [UInt64], _ after: [UInt64]) -> Bool {
        guard before.count == after.count, before.count >= 96 else { return false }
        let bands = 8
        let height = before.count / bands
        var stable: [Int] = []
        for band in 0..<bands {
            var overlap = 0
            var edges = 0
            for row in (band * height)..<((band + 1) * height) {
                overlap += (before[row] & after[row]).nonzeroBitCount
                edges += before[row].nonzeroBitCount + after[row].nonzeroBitCount
            }
            if overlap >= 32 && overlap * 5 >= edges * 2 { stable.append(band) }
        }
        guard let first = stable.first, let last = stable.last else { return false }
        return stable.count >= bands / 2 && last - first >= bands / 2
    }

    static func moved(_ before: [UInt64], _ after: [UInt64], upward: Bool) -> Bool {
        travel(before, after, upward: upward) != nil
    }

    /// Distance in sampled rows. A changed bitmap by itself has no direction.
    static func travel(_ before: [UInt64], _ after: [UInt64], upward: Bool) -> Int? {
        guard before.count == after.count, before.count >= 96 else { return nil }
        let source = upward ? after : before
        let destination = upward ? before : after
        func score(_ shift: Int) -> Double {
            let left = max(shift, 0)
            let right = max(-shift, 0)
            var both = 0
            var total = 0
            for index in 0..<(source.count - abs(shift)) {
                let src = source[left + index]
                let dst = destination[right + index]
                both += (src & dst).nonzeroBitCount
                total += src.nonzeroBitCount + dst.nonzeroBitCount
            }
            return both < 32 ? 0 : Double(both * 2) / Double(total)
        }
        let stationary = (-5...5).map(score).max() ?? 0
        guard stationary < 0.77 else { return nil }
        let minimum = max(0.58, stationary + 0.09)
        let shifts = 9..<(source.count - 36)
        var best = (score: 0.0, rows: 0)
        for shift in shifts {
            let value = score(shift)
            if value > best.score { best = (value, shift) }
        }
        guard best.score >= minimum else { return nil }
        // Repeated rows can line up in both directions. Motion must favor
        // the requested direction over an equally plausible reverse scroll.
        return shifts.contains { score(-$0) + 0.08 >= best.score } ? nil : best.rows
    }
}

extension TaskVision {
    private var bodyText: Set<String> {
        Set(lines.filter { $0.box.midY > height * 0.15 && $0.box.midY < height * 0.87 }
            .map(\.key).filter { $0.count >= 3 })
    }

    func hasNewBody(comparedTo previous: Self) -> Bool {
        let old = previous.bodyText
        let fresh = bodyText
        let shared = old.intersection(fresh).count
        let smaller = min(old.count, fresh.count)
        return smaller >= 3 && shared * 2 < smaller
    }

    var possiblePrompt: Bool { Self.possiblePrompt(in: lines) }

    static func possiblePrompt(in lines: [TaskLine]) -> Bool {
        let warnings = ["don't allow", "don’t allow", "sign in", "enter password", "enter passcode",
                        "allow", "confirm purchase", "buy now", "accept terms", "not now",
                        "不允许", "允许", "确认购买", "输入密码", "立即支付", "稍后提醒我"]
        return lines.contains { warnings.contains($0.key) }
    }
}

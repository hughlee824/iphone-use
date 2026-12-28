import Foundation
import IPhoneUseRunnerSupport

/// A narrow, contrasting rail on the outer edge. It is only a corroborating
/// cue for stopping a read, never a control, a scroll receipt or proof of absence.
struct TaskScrollIndicator {
    let top: Double
    let bottom: Double
    let trailing: Bool

    static func detect(_ image: ScreenImage, screen: ScreenRect) -> Self? {
        guard screen.width > 100, screen.height > 180 else { return nil }
        let rows = min(Int(screen.height), 1500)
        for trailing in [true, false] {
            let rect = CGRect(x: trailing ? screen.width - 10 : 0, y: 0, width: 10, height: screen.height)
            if let strip = try? image.rgb(rect: ScreenRect(rect), screen: screen, columns: 10, rows: rows),
               let thumb = detect(strip, rows: rows, trailing: trailing) { return thumb }
        }
        return nil
    }

    static func detect(_ data: Data, rows: Int, trailing: Bool) -> Self? {
        guard (180...1500).contains(rows), data.count == rows * 30 else { return nil }
        var marks = [Int]()
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for row in 0..<rows {
                func light(_ column: Int) -> Int {
                    let index = row * 30 + (trailing ? 9 - column : column) * 3
                    return (Int(bytes[index]) + Int(bytes[index + 1]) + Int(bytes[index + 2])) / 3
                }
                let inner = light(4)
                let outer = light(1)
                let contrast = abs(inner - outer)
                let tolerance = max(12, contrast / 2)
                if contrast > 18, abs(outer - light(7)) < 25,
                   abs(inner - light(3)) < tolerance, abs(inner - light(5)) < tolerance {
                    marks.append(row)
                }
            }
        }
        var longest: ClosedRange<Int>?
        var start = 0
        for (index, row) in marks.enumerated() {
            if index > 0, row - marks[index - 1] > max(rows / 65, 5) { start = index }
            let range = marks[start]...row
            guard range.count > max(24, rows / 26), range.count < rows * 3 / 4,
                  (index - start + 1) * 4 >= range.count * 3 else { continue }
            if range.count > longest?.count ?? 0 { longest = range }
        }
        guard let range = longest else { return nil }
        return Self(top: Double(range.lowerBound) / Double(rows), bottom: Double(range.upperBound) / Double(rows),
                    trailing: trailing)
    }

    func nearEnd(after prior: Self, upward: Bool) -> Bool {
        guard trailing == prior.trailing, abs((bottom - top) - (prior.bottom - prior.top)) < 0.065 else {
            return false
        }
        let advance = upward ? prior.top - top : bottom - prior.bottom
        return (-0.004...0.06).contains(advance) && (upward ? top < 0.2 : bottom > 0.8)
    }
}

/// A swipe at the end of a finite document often moves just the last few
/// lines. Pause *after that verified move*, before sending a probe gesture.
struct TaskReadBoundary {
    private var normal: [Double] = []

    mutating func scan(_ prior: TaskVision, _ next: TaskVision, upward: Bool, reading: Bool = false) -> String? {
        guard prior.height == next.height, !next.possiblePrompt else { return nil }
        // A released swipe can move zero lines. An established document
        // followed by a stationary body is a good time to show the evidence.
        // This does not establish the end of a document or suppress a new plan.
        if !next.advanced(from: prior) {
            return reading && normal.count >= 2 && next.sameBody(as: prior) ? "stationary_body" : nil
        }
        guard let travel = TaskMotion.travel(prior.edges, next.edges, upward: upward) else { return nil }
        let fraction = Double(travel) * 0.76 / Double(prior.edges.count)
        let typical = normal.sorted().dropFirst(normal.count / 2).first ?? 0
        if normal.count >= 2, fraction < min(0.22, typical * 0.60),
           let current = next.scrollIndicator, let old = prior.scrollIndicator,
           current.nearEnd(after: old, upward: upward),
           upward ? current.top < 0.15 : current.bottom > 0.85 {
            return "short_scroll_at_edge"
        }
        if fraction > 0.2 {
            normal.append(fraction)
            if normal.count > 4 { normal.removeFirst() }
            return nil
        }
        guard fraction < min(0.17, typical * 0.42) else { return nil }
        if let current = next.scrollIndicator {
            if let old = prior.scrollIndicator, current.nearEnd(after: old, upward: upward) {
                return "short_scroll_at_edge"
            }
            // A thumb may be partly occluded against a photo. Its leading
            // edge or length can be unreliable even when the end is visible.
            guard upward ? current.top < 0.20 : current.bottom > 0.80 else { return nil }
        }
        // Disappearing indicators and partial lists need a read-only review.
        // Never treat this weaker cue as a fact about the end of a list.
        return normal.count >= 2 && fraction < typical * 0.32 && next.retainsHeader(of: prior)
            ? "short_scroll" : nil
    }
}

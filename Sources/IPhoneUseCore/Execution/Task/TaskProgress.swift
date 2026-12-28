import Foundation

/// Visible, same-screen content only. Headers, clocks, keyboard candidates and
/// accessibility handles are not document anchors.
struct TaskProgress {
    static func content(_ rows: [TaskLine], height: CGFloat) -> [String: CGFloat] {
        let body = rows.filter { $0.box.midY > height * 0.15 && $0.box.midY < height * 0.87 && $0.key.count >= 2 }
        return Dictionary(grouping: body, by: \.key).compactMapValues { lines in
            lines.count == 1 ? lines.first?.box.midY : nil
        }
    }

    static func moved(_ old: [String: CGFloat], _ new: [String: CGFloat], upward: Bool) -> Bool {
        let distances = old.compactMap { key, value in
            new[key].map { upward ? $0 - value : value - $0 }
        }
        return distances.contains { delta in
            delta > 10 && distances.filter { abs($0 - delta) < 7 }.count >= 2
        }
    }

    static func replaced(_ old: [String: CGFloat], _ new: [String: CGFloat]) -> Bool {
        let shared = Set(old.keys).intersection(new.keys).count
        let size = min(old.count, new.count)
        return size >= 3 && size - shared >= 2 && shared * 4 <= size * 3
    }

    let moved: Bool
    let changed: Bool
    let method: String?

    init(_ source: TaskPage, _ target: TaskPage, before: TaskVision, after: TaskVision, upward: Bool) {
        let old = Self.content(source.labels, height: before.height)
        let new = Self.content(target.labels, height: after.height)
        changed = after.advanced(from: before)
        if Self.moved(old, new, upward: upward) {
            method = "ax_shift"
        } else if after.movedText(from: before, upward: upward) {
            method = "ocr_shift"
        } else if TaskMotion.moved(before.edges, after.edges, upward: upward) {
            method = "pixel_shift"
        } else {
            moved = false
            if changed && Self.replaced(old, new) {
                method = "ax_body"
            } else if changed && after.hasNewBody(comparedTo: before) {
                method = "ocr_body"
            } else {
                method = nil
            }
            return
        }
        moved = true
    }
}

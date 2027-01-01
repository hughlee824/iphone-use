import Foundation
import IPhoneUseRunnerSupport

extension TaskVision {
    // Positive visual evidence for an explicit Home start, including an
    // independent observation archived outside a task. Never supplies a bundle.
    func showsLauncher(width: CGFloat) -> Bool {
        guard textAvailable, !possiblePrompt, height > width, width > 0 else { return false }
        let captions = lines.filter {
            $0.confidence >= 0.4 && $0.key.count >= 2 && $0.box.width < width * 0.25
                && $0.box.height < width * 0.055 && $0.box.midY > height * 0.1 && $0.box.midY < height * 0.81
        }
        // Two rows of short captions on the same regularly spaced columns.
        // Ignore badges and widgets between them. A list or a dock alone is insufficient.
        for columns in [4, 3] {
            let pitch = width * 0.92 / CGFloat(columns)
            var rows: [(y: CGFloat, slots: Set<Int>)] = []
            for line in captions.sorted(by: { $0.box.midY < $1.box.midY }) {
                let column = (line.box.midX - width * 0.04) / pitch - 0.5
                let slot = Int(column.rounded())
                guard (0..<columns).contains(slot), abs(column - CGFloat(slot)) < 0.10 else { continue }
                if let last = rows.indices.last, line.box.midY - rows[last].y < pitch * 0.08 {
                    rows[last].slots.insert(slot)
                } else {
                    rows.append((line.box.midY, [slot]))
                }
            }
            let aligned = rows.filter { $0.slots.count >= 3 }
            for upper in aligned {
                for lower in aligned where lower.y > upper.y {
                    let gap = (lower.y - upper.y) / pitch
                    if (0.85...1.45).contains(gap), upper.slots.intersection(lower.slots).count >= 3 {
                        return true
                    }
                }
            }
        }
        return false
    }
}

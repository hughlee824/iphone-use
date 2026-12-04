import Foundation

// Find a persistent, bounded patch across twelve pre-action samples. A single large change is insufficient.
struct PreviewMotionLearner {
    private var last: [UInt8]?
    private var history: [UInt16]
    private var comparisons = 0
    let grid: PreviewMotionGrid

    init(grid: PreviewMotionGrid) {
        self.grid = grid
        history = Array(repeating: 0, count: grid.rows * grid.columns)
    }

    mutating func record(_ samples: [UInt8]) -> CGRect? {
        defer { last = samples }
        guard let last, samples.count == last.count, samples.count == history.count * 9 else { return nil }
        comparisons = min(11, comparisons + 1)
        var active = Set<Int>()
        for index in history.indices {
            var count = 0
            for offset in (index * 9)..<(index * 9 + 9) {
                if abs(Int(samples[offset]) - Int(last[offset])) > 8 { count += 1 }
                if count == 2 { break }
            }
            // One bit per pair of samples. Require activity in both halves of the eleven comparisons.
            let bits = (history[index] << 1 | (count >= 2 ? 1 : 0)) & 0x7ff
            history[index] = bits
            if bits.nonzeroBitCount >= 3, bits & 0x7c0 != 0, bits & 0x1f != 0 { active.insert(index) }
        }
        guard comparisons == 11 else { return nil }
        return dominantBounds(active)
    }

    private func dominantBounds(_ active: Set<Int>) -> CGRect? {
        var remaining = active, largest = [Int]()
        guard active.count >= 4, active.count <= history.count / 4 else { return nil }
        while let seed = remaining.popFirst() {
            var component = [seed], index = 0
            while index < component.count {
                let pos = component[index], row = pos / grid.columns, col = pos % grid.columns
                for adjacentRow in max(0, row - 1)...min(grid.rows - 1, row + 1) {
                    for adjacentCol in max(0, col - 1)...min(grid.columns - 1, col + 1) {
                        if let next = remaining.remove(adjacentRow * grid.columns + adjacentCol) {
                            component.append(next)
                        }
                    }
                }
                index += 1
            }
            if component.count > largest.count { largest = component }
        }
        guard largest.count >= 4, largest.count * 100 >= active.count * 55 else { return nil }
        let cols = largest.map { $0 % grid.columns }, rows = largest.map { $0 / grid.columns }
        let left = cols.min()!, right = cols.max()!, top = rows.min()!, bottom = rows.max()!
        guard largest.count * 100 >= (1 + right - left) * (1 + bottom - top) * 18 else { return nil }
        let minX = max(0, left - 1) * grid.tile, minY = max(0, top - 1) * grid.tile
        let maxX = min(grid.nativeWidth, (right + 2) * grid.tile)
        let maxY = min(grid.nativeHeight, (bottom + 2) * grid.tile)
        guard (maxX - minX) * (maxY - minY) * 4 <= grid.nativeWidth * grid.nativeHeight else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

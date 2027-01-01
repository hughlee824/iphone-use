import Foundation
import IPhoneUseRunnerSupport

/// Per uncommitted word. Keep candidate text, never a coordinate or AX reference,
/// across observations. A late frame must not repeat a scroll or expansion.
struct KeyboardPages {
    enum Movement {
        case expand(ScreenRect)
        case scroll(ScreenRect)
    }

    private var expanded: Bool
    private var visited = Set<[String]>()

    init(expanded: Bool = false) { self.expanded = expanded }

    mutating func next(in keyboard: SystemKeyboard, literal: Bool) -> Movement? {
        // The original Latin spelling may be clipped in the strip. A single
        // expansion can reveal it. Later pages are phonetic conversions.
        if literal && (expanded || keyboard.grid != nil || !keyboard.numbered) { return nil }
        if let grid = keyboard.grid, let cells = keyboard.cells, !cells.isEmpty {
            guard visited.count < 8, visited.insert(cells.map(\.word)).inserted else { return nil }
            return .scroll(grid)
        }
        guard !expanded, visited.isEmpty, let arrow = keyboard.expand else { return nil }
        expanded = true
        return .expand(arrow)
    }

    // Keep both endpoints in the collection. The overlap preserves clipped rows.
    static func drag(in grid: ScreenRect) -> (start: CGPoint, end: CGPoint) {
        let box = grid.cgRect
        let start = CGPoint(x: box.midX, y: box.maxY - box.height * 0.14)
        let end = CGPoint(x: box.midX, y: box.minY + box.height * 0.14)
        return (start, end)
    }
}

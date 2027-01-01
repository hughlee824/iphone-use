import Foundation

extension TaskPage {
    /// Prefer a still touch-down patch when two observations of this
    /// panel are available. All candidate points come from the live frame.
    func galleryPath(in pane: CGRect?, image: TaskVision?) throws -> (CGPoint, CGPoint) {
        let screen = frame.bounds
        let area = pane?.intersection(screen) ?? screen
        let center = pane == nil ? screen.height * 0.43 : area.midY
        let margin = area.insetBy(dx: min(32, area.width * 0.1), dy: min(32, area.height * 0.1))
        var best: (CGPoint, CGPoint)?
        var score = Int.max
        let canRank = priorGalleryBody != nil && image != nil && pane != nil
        for offset in [0.0, 0.12, -0.12, 0.24, -0.24] {
            let level = center + offset * area.height
            for ratio in [0.77, 0.7, 0.83, 0.64] {
                let start = CGPoint(x: area.minX + area.width * ratio, y: level)
                let end = CGPoint(x: area.minX + area.width * 0.23, y: level)
                guard margin.contains(start), margin.contains(end),
                      frame.bounds.contains(start), frame.bounds.contains(end) else { continue }
                guard canRank, let body = priorGalleryBody, let image else { return (start, end) }
                let change = image.patchChange(at: start, from: body, screen: screen)
                if change == 0 { return (start, end) }
                if change < score { best = (start, end); score = change }
            }
            if pane == nil { break }
        }
        guard let best else { throw TaskTarget.missing }
        return best
    }
}

extension TaskVision {
    /// Rank candidates using the reader's existing 72 x 120 sample.
    func patchChange(at point: CGPoint, from prior: Data, screen: CGRect) -> Int {
        guard body.count == 72 * 120 * 3, prior.count == body.count else { return 0 }
        let width = screen.width * 0.92 / 72
        let height = screen.height * 0.66 / 120
        let column = Int((point.x - screen.width * 0.04) / width)
        let center = Int((point.y - screen.height * 0.17) / height)
        let across = Int(ceil(32 / width)), down = Int(ceil(32 / height))
        guard column >= across, column + across < 72, center >= down, center + down < 120 else { return Int.max - 1 }
        var changed = 0
        for row in (center - down)...(center + down) {
            let base = (row * 72 + column - across) * 3
            let end = base + (2 * across + 1) * 3
            for index in base..<end where abs(Int(body[index]) - Int(prior[index])) > 8 { changed += 1 }
        }
        return changed
    }
}

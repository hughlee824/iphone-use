import Foundation

extension TaskVision {
    fileprivate func isLastPage(_ index: TaskGalleryIndex?) -> Bool {
        if let index, index.page == index.count { return true }
        if let counter, counter.page == counter.count { return true }
        return false
    }

    var counter: (page: Int, count: Int)? {
        for row in lines where row.box.midY < height * 0.55 {
            let parts = row.key.replacingOccurrences(of: " ", with: "").split(separator: "/")
            if parts.count == 2, let number = Int(parts[0]), let total = Int(parts[1]),
               (2...100).contains(total), (1...total).contains(number) { return (number, total) }
        }
        return nil
    }

    func turnedPage(to next: TaskVision) -> Bool {
        if let before = counter, let after = next.counter {
            return before.count == after.count && before.page + 1 == after.page
        }
        return next.retainsHeader(of: self) && next.advanced(from: self)
    }

    func movedText(from previous: TaskVision, upward: Bool) -> Bool {
        let old = Dictionary(grouping: previous.lines.filter {
            $0.box.midY > height * 0.12 && $0.box.midY < height * 0.89
        }, by: \.key)
        for row in lines where row.key.count >= 3 && row.box.midY > height * 0.12 && row.box.midY < height * 0.89 {
            guard let candidates = old[row.key], candidates.count == 1, let match = candidates.first,
                  abs(match.box.midX - row.box.midX) < 22 else { continue }
            let delta = row.box.midY - match.box.midY
            if upward ? delta > 18 : delta < -18 { return true }
        }
        return false
    }
}

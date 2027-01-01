import Foundation

extension TaskString {
    /// A wrapped caption can have different spacing, punctuation and
    /// trailing decorations in AX and on screen.
    static func caption(_ label: String) -> String {
        key(label).filter { !$0.isWhitespace && !"，。！？…、!?,.·“”".contains($0) }
    }
}

extension TaskPage {
    /// A multilingual reader can misread a letter in a Latin title. Only
    /// request a second reading on a miss. The full reader owns the line
    /// geometry, and the other reader must see the exact requested title
    /// on that line in the same image. Neither can select a near match.
    func alternateCaption(_ title: String, in lines: [TaskLine]) -> TaskLine? {
        let wanted = TaskString.displayTitle(title)
        guard TaskString.latin(wanted) else { return nil }
        let candidates = lines.filter { line in
            let seen = TaskString.displayTitle(line.text)
            guard seen.count == wanted.count, TaskString.latin(seen) else { return false }
            var difference = false
            for (observed, expected) in zip(seen, wanted) where observed != expected {
                guard !difference, observed.isLetter, expected.isLetter else { return false }
                difference = true
            }
            return difference
        }
        guard candidates.count == 1, let row = candidates.first,
              let quick = quickCaptions(wait: 0.42) else { return nil }
        let readings = quick.lines.filter { TaskString.displayTitle($0.text) == wanted }
        guard readings.count == 1, let match = readings.first,
              row.box.contains(CGPoint(x: match.box.midX, y: match.box.midY)),
              match.box.contains(CGPoint(x: row.box.midX, y: row.box.midY)) else { return nil }
        return TaskLine(text: match.text, box: row.box, confidence: row.confidence)
    }
}

import CryptoKit
import Foundation

extension TaskFrame {
    mutating func recordLookupHints(_ nodes: [AXNode]) {
        pendingRowKeys = Self.pendingRows(nodes, in: bounds)
        singlePageList = Self.hasSinglePageList(nodes, in: bounds) ? true : nil
    }

    /// A full-height list's vertical scrollbar may describe the entire list
    /// as one page. Use that hint only to plan an implicit navigation lookup.
    /// It supplies neither an action target nor evidence of task completion.
    static func hasSinglePageList(_ nodes: [AXNode], in screen: CGRect) -> Bool {
        for node in nodes where !node.label.isEmpty {
            guard let parent = node.parent, nodes.indices.contains(parent),
                  ["table", "collection_view", "scroll_view"].contains(nodes[parent].role),
                  node.attributes["externalProcessReference"] as? Bool != true,
                  let rect = NativeTextResponder.rect(node), rect.width < screen.width * 0.15,
                  screen.intersection(rect).height > screen.height * 0.5 else { continue }
            let label = TaskString.key(node.label).filter { $0.isLetter || $0.isNumber }
            if ["verticalscrollbar1page", "垂直滚动条1页", "垂直捲軸1頁"].contains(label) { return true }
        }
        return false
    }

    /// Keep only comparison keys for captions with an unanswered visibility
    /// query. They are neither visible content nor targets for an action.
    static func pendingRows(_ nodes: [AXNode], in screen: CGRect) -> [Data]? {
        var keys = Set<Data>()
        for node in nodes where node.attributes["candidateVisibilityUnknown"] as? Bool == true {
            guard node.attributes["visible"] == nil, node.attributes["hidden"] as? Bool != true,
                  node.attributes["externalProcessReference"] as? Bool != true,
                  ["cell", "row", "list_item", "table_row", "unknown", "link", "button", "text", "static_text"]
                    .contains(node.role),
                  let box = NativeTextResponder.rect(node), !box.isEmpty,
                  screen.contains(CGPoint(x: box.midX, y: box.midY)) else { continue }
            let label = TaskString.key(String(node.label.prefix(200).prefix { !",，•".contains($0) }))
            if !label.isEmpty { keys.insert(rowKey(label)) }
            if keys.count == 64 { break }
        }
        return keys.isEmpty ? nil : keys.sorted { $0.lexicographicallyPrecedes($1) }
    }

    private static func rowKey(_ key: String) -> Data {
        Data(SHA256.hash(data: Data(key.utf8)).prefix(16))
    }

    func awaitingRow(_ label: String) -> Bool {
        pendingRowKeys?.contains(Self.rowKey(TaskString.key(label))) == true
    }
}

extension TaskVision {
    /// A weak match can spend one observation, never a gesture or a 'found'.
    /// Icons and punctuation can be fused with text or split its words.
    func suggestsRow(_ label: String) -> Bool {
        if headingHints.contains(where: { TaskReadCondition.heading($0.text, matches: label) }) { return true }
        let needle = TaskString.key(label).filter { $0.isLetter || $0.isNumber }
        guard !needle.isEmpty else { return false }
        var fragments: [(String, CGRect)] = []
        for line in lines where line.box.midY > height * 0.05 && line.box.midY < height * 0.97 {
            let key = line.key.filter { $0.isLetter || $0.isNumber }
            guard !key.isEmpty else { continue }
            if key == needle || (needle.count > 1 && key.contains(needle)) { return true }
            if needle.count >= 6, key.count == needle.count,
               zip(key, needle).filter({ $0 != $1 }).count == 1 { return true }
            if key.count < needle.count, needle.contains(key) { fragments.append((key, line.box)) }
        }
        return Self.assembled(needle, fragments: fragments)
    }

    private static func assembled(_ needle: String, fragments: [(String, CGRect)]) -> Bool {
        guard fragments.count > 1 else { return false }
        let rows = fragments.sorted { $0.1.minY < $1.1.minY }
        for (head, box) in rows where needle.hasPrefix(head) {
            var text = head, edge = box.maxX
            let inset = max(box.height, 8)
            let neighbors = rows.filter { abs($0.1.midY - box.midY) < inset * 0.6 && $0.1.minX >= edge - 2 }
            for (tail, rest) in neighbors.sorted(by: { $0.1.minX < $1.1.minX }) {
                if rest.minX - edge > inset * 2 { break }
                text += tail
                if text == needle { return true }
                if !needle.hasPrefix(text) { break }
                edge = rest.maxX
            }
        }
        return false
    }
}

extension TaskExecution {
    func supplementLookup(_ page: TaskPage) throws -> TaskPage {
        let live = try refresh(page)
        try validate(live)
        guard !live.frame.visual else { throw Self.noFrame }
        live.lookupSupplemented = true
        return live
    }

    /// After an AX miss, either find the requested row on the current
    /// observation (nil), or give the reader the pixels for its next move.
    /// Re-enter at the lookup, not at the swipe, after each supplement.
    func lookupRow(_ step: TaskStep, on page: inout TaskPage) throws -> TaskVision? {
        if !page.lookupSupplemented && page.frame.awaitingRow(step.text) {
            page = try supplementLookup(page)
            if try page.target(step, allowVision: false) != nil { return nil }
        }
        var image = try readingImage(page, wait: page.labels.count < 3 ? 1.2 : 0.35)
        let next = pending.first?.kind == .find ? pending.dropFirst().first : pending.first
        let navigating = next?.kind == .navigate && next?.text == step.text
        if try page.shouldSupplement(step, image: image, navigating: navigating) {
            page = try supplementLookup(page)
            if try page.target(step, allowVision: false) != nil { return nil }
            image = try readingImage(page, wait: 0.55)
        }
        guard !page.frame.visual else { return image }
        if !image.textAvailable || (image.fastReading && image.suggestsRow(step.text)) {
            let accurate = try page.vision(wait: 0.45)
            if accurate.textAvailable { image = accurate }
        }
        if !image.fastReading, try page.visualFind(step, image: image) != nil { return nil }
        return image
    }
}

extension TaskPage {
    func shouldSupplement(_ step: TaskStep, image: TaskVision, navigating: Bool) throws -> Bool {
        guard !lookupSupplemented else { return false }
        if frame.visual { return !image.textAvailable || lookupCue(step.text, image: image) }
        if frame.partial && (!image.textAvailable || labels.isEmpty) { return true }
        // A complete visibility pass can still precede an animating row.
        // Keep an exact, authoritative find. A weak cue costs one observation.
        guard image.suggestsRow(step.text) else { return false }
        if frame.partial || image.fastReading { return true }
        guard let hit = try visualFind(step, image: image) else { return true }
        return navigating && !isNavigation(at: hit.point)
    }

    func lookupCue(_ label: String, image: TaskVision) -> Bool {
        if image.suggestsRow(label) { return true }
        guard frame.visual, TaskString.latin(label) else { return false }
        // Two recognizers can disagree. A positive from either is sufficient
        // to request AX, and neither supplies a visual-only tap point.
        if image.fastReading { return (try? vision(wait: 0.12).suggestsRow(label)) == true }
        return quickCaptions(wait: 0.12)?.suggestsRow(label) == true
    }
}

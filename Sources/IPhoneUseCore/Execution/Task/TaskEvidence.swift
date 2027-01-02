import Foundation

/// Bounded, task-local reading history. Store content and provenance only.
/// These rows have no target identity and never participate in hit testing.
struct TaskEvidence {
    private let delegated: Bool
    private let pageLimit: Int
    var items: TaskItems?
    private var seen = Set<String>()
    private var savedPassages = Set<String>()
    private var characters = 0
    private(set) var pages: [[String: Any]] = []
    private(set) var truncated = false
    private(set) var hits = Set<String>()

    init(delegated: Bool = false) {
        self.delegated = delegated
        // The window bounds context size, never task length. The thread
        // also retains earlier pages already delivered during review.
        pageLimit = delegated ? 48 : 16
    }

    mutating func restore(_ history: [TaskReply], truncated: Bool) {
        pages = history
        self.truncated = truncated
        for text in history.flatMap({ $0["lines"] as? [String] ?? [] }) {
            seen.insert(TaskString.key(text))
            characters += text.count
        }
        for row in history.flatMap({ $0["readRows"] as? [TaskReply] ?? [] }) {
            characters += Self.length(row)
        }
    }

    /// Keep the observed starting value independently of what happened to
    /// the input. Do not collect keyboard legends or unrelated suggestions.
    mutating func emptySearch(on id: String) {
        if let index = pages.lastIndex(where: { $0["observation"] as? String == id }) {
            pages[index]["emptySearchBeforeInput"] = true
        } else {
            makeRoom()
            pages.append(["observation": id, "emptySearchBeforeInput": true,
                          "sources": ["ax"], "lines": [String](), "visualOnly": false])
        }
    }

    mutating func collect(_ page: TaskPage, vision: TaskVision?, terms: [String],
                          identities: [TaskReadIdentity] = [], rowsOnly: Bool = false) {
        let frame = page.frame
        let merge = pages.last?["observation"] as? String == frame.observation
        if !merge { makeRoom() }
        let lines = rowsOnly ? [] : ordered(page.labels + (vision?.lines ?? []))
        let prior = merge ? pages.removeLast() : [:]
        var rows = prior["lines"] as? [String] ?? []
        var count = rows.reduce(0) { $0 + $1.count }
        let passages = retainPassages(frame, prior: prior, count: &count)
        let fields = retainRows(page, vision: vision, prior: prior)
        let delivered = Set(fields.flatMap { $0["fields"] as? [String] ?? [] }.map { Data($0.utf8) })
        var matches = Set(prior["matchedTerms"] as? [String] ?? [])
        for line in lines where line.box.midY > frame.screen.height * 0.045 {
            let value = String(line.text.prefix(380))
            let key = TaskString.key(value)
            guard !key.isEmpty else { continue }
            let found = terms.filter { TaskString.contains(key, $0) }
            hits.formUnion(found)
            matches.formUnion(found)
            guard !seen.contains(scoped(key)), !delivered.contains(Data(value.utf8)) else { continue }
            guard characters + value.count <= 10_000, count + value.count <= 2000 || !found.isEmpty else {
                truncated = true
                continue
            }
            seen.insert(scoped(key))
            rows.append(value)
            count += value.count
            characters += value.count
        }
        var sources = frame.visual ? [String]() : ["ax"]
        if vision?.textAvailable == true || (prior["sources"] as? [String])?.contains("ocr") == true {
            sources.append("ocr")
        }
        var item: TaskReply = ["observation": frame.observation, "lines": rows, "visualOnly": frame.visual,
                               "sources": sources, "ocrWaitMs": page.waitMilliseconds]
        if vision?.fastReading == true { item["fastReading"] = true }
        item["axPassages"] = passages.isEmpty ? nil : passages
        item["readRows"] = fields.isEmpty ? nil : fields
        if !matches.isEmpty { item["matchedTerms"] = matches.sorted() }
        if let counter = vision?.counter { item["page"] = [counter.page, counter.count] }
        item["document"] = prior["document"]
        item["matchedIdentifiers"] = prior["matchedIdentifiers"]
        item["emptySearchBeforeInput"] = prior["emptySearchBeforeInput"]
        if !identities.isEmpty {
            // A repeated list identifier can name hundreds of rows. Keep
            // the original per-observation bound of ten requested terms.
            let hints = identities.prefix(10)
            truncated = truncated || hints.count != identities.count
            item["matchedIdentifiers"] = hints.map { $0.evidence }
        }
        item["item"] = items?.active
        items?.record(frame.observation)
        pages.append(item)
    }

    mutating func landmark(_ id: String, kind: String) {
        if let index = pages.lastIndex(where: { $0["observation"] as? String == id }) {
            pages[index]["document"] = kind
        }
    }

    // Identical labels on two entries may describe two independent facts.
    private func scoped(_ value: String) -> String {
        items.map { "\($0.active):\(value)" } ?? value
    }

    private mutating func makeRoom(reserving amount: Int = 2_000) {
        while pages.count >= pageLimit || (delegated && characters + amount > 10_000 && pages.count > 1) {
            // Prefer removing an ordinary intermediate page. Keep recent
            // evidence flowing even if every old page contained a match.
            let candidate = pages.indices.dropFirst().first {
                pages[$0]["matchedTerms"] == nil && pages[$0]["emptySearchBeforeInput"] == nil &&
                    pages[$0]["document"] == nil
            }
            let removed = pages.remove(at: candidate ?? 1)
            for row in removed["readRows"] as? [TaskReply] ?? [] {
                characters -= Self.length(row)
            }
            let prefix = (removed["item"] as? Int).map { "\($0):" } ?? ""
            for line in removed["lines"] as? [String] ?? [] {
                characters -= line.count
                seen.remove(prefix + TaskString.key(line))
            }
            for text in removed["axPassages"] as? [String] ?? [] {
                characters -= text.count
                savedPassages.remove(prefix + text)
            }
            truncated = true
        }
    }

    private static func length(_ row: TaskReply) -> Int {
        (row["fields"] as? [String] ?? []).reduce(0) { $0 + $1.count }
    }

    // Keep each row intact. The same observation may later acquire full OCR.
    // Never renumber a field already delivered to the planner.
    private mutating func retainRows(_ page: TaskPage, vision: TaskVision?, prior: TaskReply) -> [TaskReply] {
        var result = prior["readRows"] as? [TaskReply] ?? []
        guard delegated, let rows = page.frame.textRows else { return result }
        let saved = Set(result.compactMap { $0["id"] as? String })
        let bottom = page.contentBottom
        var room = 2_400 - result.reduce(0) { $0 + Self.length($1) }
        for (offset, row) in rows.enumerated() {
            let id = "\(page.frame.observation).r\(offset + 1)"
            guard !saved.contains(id),
                  let entry = row.evidence(id: id, vision: vision, bottom: bottom) else { continue }
            let size = Self.length(entry)
            // An intact row can be larger than the default headroom, or
            // arrive after an earlier passage on the same observation.
            if size <= room, characters + size > 10_000 { makeRoom(reserving: size) }
            guard size <= room, characters + size <= 10_000 else { truncated = true; continue }
            room -= size
            characters += size
            result.append(entry)
        }
        if !saved.isEmpty && result.count != saved.count {
            result.sort {
                let first = $0["id"] as? String ?? ""
                let second = $1["id"] as? String ?? ""
                return first.compare(second, options: .numeric) == .orderedAscending
            }
        }
        return result
    }

    // These words can outlive the opening image during a local read. Keep
    // them out of term matching, OCR, control selection and scroll decisions.
    private mutating func retainPassages(_ frame: TaskFrame, prior: TaskReply, count: inout Int) -> [String] {
        guard delegated, !frame.visual, let texts = frame.axPassages else { return [] }
        var passages = prior["axPassages"] as? [String] ?? []
        count += passages.reduce(0) { $0 + $1.count }
        for text in texts where !text.isEmpty && !savedPassages.contains(scoped(text)) {
            let room = min(2_000 - count, 10_000 - characters)
            guard room > 0 else { truncated = true; break }
            let piece = String(text.prefix(room))
            if piece != text { truncated = true }
            savedPassages.insert(scoped(piece))
            passages.append(piece)
            characters += piece.count
            count += piece.count
        }
        return passages
    }

    /// OCR and AX give different heights to cells on the same baseline.
    /// Group against the first center of each row, then read across it.
    /// A tolerance inside the sort predicate would not be transitive.
    private func ordered(_ items: [TaskLine]) -> [TaskLine] {
        var lines = items.sorted { ($0.box.midY, $0.box.midX) < ($1.box.midY, $1.box.midX) }
        guard delegated else { return lines }
        var start = 0
        while start < lines.count {
            let first = lines[start].box
            var end = start + 1
            while end < lines.count {
                let box = lines[end].box
                let tolerance = min(8, min(first.height, box.height) * 0.4)
                if box.midY - first.midY > tolerance { break }
                end += 1
            }
            if end > start + 1 { lines[start..<end].sort { $0.box.midX < $1.box.midX } }
            start = end
        }
        return lines
    }
}

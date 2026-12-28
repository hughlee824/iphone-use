import Foundation

/// Bounded, task-local reading history. Store content and provenance only.
/// These rows have no target identity and never participate in hit testing.
struct TaskEvidence {
    private let delegated: Bool
    private let pageLimit: Int
    private var seen = Set<String>()
    private var savedPassages = Set<String>()
    private var characters = 0
    private(set) var pages: [[String: Any]] = []
    private(set) var truncated = false
    private(set) var hits = Set<String>()

    init(delegated: Bool = false) {
        self.delegated = delegated
        // Include a slot for every bounded operation, even if the only
        // novelty was a screenshot or an updated field. The total text limit
        // remains unchanged. Local checkpoint size stays compatible.
        pageLimit = delegated ? 48 : 16
    }

    mutating func restore(_ history: [TaskReply], truncated: Bool) {
        pages = history
        self.truncated = truncated
        for text in history.flatMap({ $0["lines"] as? [String] ?? [] }) {
            seen.insert(TaskString.key(text))
            characters += text.count
        }
    }

    /// Keep the observed starting value independently of what happened to
    /// the input. Do not collect keyboard legends or unrelated suggestions.
    mutating func emptySearch(on id: String) {
        if let index = pages.lastIndex(where: { $0["observation"] as? String == id }) {
            pages[index]["emptySearchBeforeInput"] = true
        } else if pages.count < pageLimit {
            pages.append(["observation": id, "emptySearchBeforeInput": true,
                          "sources": ["ax"], "lines": [String](), "visualOnly": false])
        } else {
            truncated = true
        }
    }

    mutating func collect(_ page: TaskPage, vision: TaskVision?, terms: [String],
                          identities: [TaskReadIdentity] = []) {
        let frame = page.frame
        let merge = pages.last?["observation"] as? String == frame.observation
        guard merge || pages.count < pageLimit else {
            truncated = true
            return
        }
        let lines = ordered(page.labels + (vision?.lines ?? []))
        let prior = merge ? pages.removeLast() : [:]
        var rows = prior["lines"] as? [String] ?? []
        var count = rows.reduce(0) { $0 + $1.count }
        let passages = retainPassages(frame, prior: prior, count: &count)
        var matches = Set(prior["matchedTerms"] as? [String] ?? [])
        for line in lines where line.box.midY > frame.screen.height * 0.045 {
            let value = String(line.text.prefix(380))
            let key = TaskString.key(value)
            guard !key.isEmpty else { continue }
            let found = terms.filter { TaskString.contains(key, $0) }
            hits.formUnion(found)
            matches.formUnion(found)
            guard !seen.contains(key) else { continue }
            guard characters + value.count <= 10_000, count + value.count <= 2000 || !found.isEmpty else {
                truncated = true
                continue
            }
            seen.insert(key)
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
        if !matches.isEmpty { item["matchedTerms"] = matches.sorted() }
        if let counter = vision?.counter { item["page"] = [counter.page, counter.count] }
        item["matchedIdentifiers"] = prior["matchedIdentifiers"]
        item["emptySearchBeforeInput"] = prior["emptySearchBeforeInput"]
        if !identities.isEmpty {
            // A repeated list identifier can name hundreds of rows. Keep
            // the original per-observation bound of ten requested terms.
            let hints = identities.prefix(10)
            truncated = truncated || hints.count != identities.count
            item["matchedIdentifiers"] = hints.map { $0.evidence }
        }
        pages.append(item)
    }

    // These words can outlive the opening image during a local read. Keep
    // them out of term matching, OCR, control selection and scroll decisions.
    private mutating func retainPassages(_ frame: TaskFrame, prior: TaskReply, count: inout Int) -> [String] {
        guard delegated, !frame.visual, let texts = frame.axPassages else { return [] }
        var passages = prior["axPassages"] as? [String] ?? []
        count += passages.reduce(0) { $0 + $1.count }
        for text in texts where !text.isEmpty && !savedPassages.contains(text) {
            let room = min(2_000 - count, 10_000 - characters)
            guard room > 0 else { truncated = true; break }
            let piece = String(text.prefix(room))
            if piece != text { truncated = true }
            savedPassages.insert(text)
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

import Foundation

/// One ephemeral planner thread, one append-only history. A corrected
/// proposal can reuse the identical current image. New observations always
/// retain their own live AX projection, even when the pixels look the same.
struct TaskReviewHistory {
    private var sent: [String: Data] = [:]
    private var actionCount = 0
    private var pictures: [Data: String] = [:]

    func previousImage(_ digest: Data) -> String? { pictures[digest] }

    mutating func rememberImage(_ id: String, digest: Data) -> String? {
        if let original = pictures[digest] { return original }
        pictures[digest] = id
        return nil
    }

    mutating func update(_ context: inout TaskReply) throws {
        let pages = context["evidence"] as? [TaskReply] ?? []
        let actions = context["actions"] as? [TaskReply] ?? []
        let prior = Set(sent.keys)
        var additions: [TaskReply] = []
        for var page in pages {
            guard let id = page["observation"] as? String else { throw TaskPlan.invalid }
            // OCR can finish after the first read. Replace the entry even
            // if it only gained a new identifier or evidence term.
            page.removeValue(forKey: "ocrWaitMs")
            let encoded = try JSONSerialization.data(withJSONObject: page, options: .sortedKeys)
            if sent[id] != encoded {
                sent[id] = encoded
                // Current AX may already carry the passage. Check the actual
                // bounded text, then send only missing words with their source.
                if id == context["observation"] as? String, let current = context["ax"] as? String,
                   let passages = page["axPassages"] as? [String] {
                    let missing = passages.filter { !current.contains(quoted($0)) }
                    page["axPassages"] = missing.isEmpty ? nil : missing
                }
                additions.append(page)
            }
        }
        context["evidence"] = additions
        context["actions"] = Array(actions.dropFirst(actionCount))
        if !prior.isEmpty { context["priorEvidence"] = prior.sorted() }
        if actionCount > 0 { context["priorActionCount"] = actionCount }
        actionCount = actions.count
    }
}

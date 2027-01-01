import Foundation

/// One ephemeral planner thread, one append-only history. A corrected
/// proposal can reuse the identical current image. New observations always
/// retain their own live AX projection, even when the pixels look the same.
struct TaskReviewHistory {
    private var sent: [String: Data] = [:]
    private var counts: [String: Int] = [:]
    private var pictures: [Data: String] = [:]

    func previousImage(_ digest: Data) -> String? { pictures[digest] }

    mutating func rememberImage(_ id: String, digest: Data) -> String? {
        if let original = pictures[digest] { return original }
        pictures[digest] = id
        return nil
    }

    mutating func update(_ context: inout TaskReply) throws {
        let pages = context["evidence"] as? [TaskReply] ?? []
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
        appendVisits(to: &context)
        if !prior.isEmpty { context["priorEvidence"] = prior.sorted() }
        for (key, field) in [("actions", "priorActionCount"), ("reading", "priorReadingCount"),
                             ("completed", "priorCompletedCount")] {
            guard let entries = context[key] as? [TaskReply] else { continue }
            if let count = counts[key], count > 0 {
                context[field] = count
                context[key] = Array(entries.dropFirst(count))
            }
            counts[key] = entries.count
        }
    }

    /// These lists are append-only for one intent and one thread. Retain
    /// the current item and the request on every turn, including a correction.
    private mutating func appendVisits(to context: inout TaskReply) {
        guard var items = context["items"] as? TaskReply,
              let visits = items["visits"] as? [TaskReply] else { return }
        if let list = items["listViews"] as? [String] {
            items["listViews"] = Array(list.dropFirst(counts["listViews", default: 0]))
            counts["listViews"] = list.count
        }
        items["visits"] = visits.compactMap { entry -> TaskReply? in
            guard let item = entry["item"] as? Int,
                  let ids = entry["observations"] as? [String] else { return entry }
            let key = "visit-\(item)"
            let prior = counts.updateValue(ids.count, forKey: key)
            guard let prior else { return entry }
            if prior == ids.count { return nil }
            return ["item": item, "observations": Array(ids.dropFirst(prior))]
        }
        context["items"] = items
    }
}

extension TaskController {
    func reviewImages(_ page: TaskPage?, context: inout TaskReply) throws -> [PlannerAttachment] {
        let id = page?.frame.observation
        var earlier: [String] = []
        var images: [PlannerAttachment] = []
        var aliases = archive.aliases
        // Prefer sending the current image last when several new frames
        // contain exactly the same pixels. AX and citations keep their IDs.
        let png = try page?.png()
        let prior = page.flatMap { history.rememberImage($0.frame.observation, digest: $0.frame.digest) }
        var current: PlannerAttachment?
        for picture in pictures {
            let original = history.rememberImage(picture.id, digest: picture.digest) ?? picture.id
            if original == id {
                current = picture.attachment
            } else if original == picture.id, !deliveredImages.contains(original) {
                earlier.append(picture.id)
                images.append(picture.attachment)
            }
            if original != picture.id { aliases[picture.id] = original }
            for alias in picture.aliases where alias != original { aliases[alias] = original }
            deliveredImages.insert(picture.id)
        }
        if let id, let png {
            if let prior {
                context["imageAlreadyProvided"] = true
                if prior != id { aliases[id] = prior }
            } else {
                images.append(current ?? PlannerAttachment(png, compact: true))
            }
            context["currentImage"] = id
            deliveredImages.insert(id)
        }
        archive = TaskPictures()
        deliveredImages.formUnion(aliases.keys)
        let views = queryViews.filter { deliveredImages.contains($0.observation) }
        if !views.isEmpty {
            context["queryViews"] = views.map { ["query": $0.query, "observation": $0.observation] }
        }
        if !aliases.isEmpty { context["sameImageAs"] = aliases }
        context["earlierImages"] = earlier
        delivered.formUnion(deliveredImages)
        return images
    }
}

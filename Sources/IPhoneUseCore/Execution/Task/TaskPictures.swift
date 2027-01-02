import Foundation

/// Unsent visual evidence for one review. No live pages, controls or coordinates.
struct TaskPictures {
    enum Priority: Int {
        case ordinary, anchor, origin, opening, result, navigation, passage
    }

    struct Picture {
        let id: String
        let digest: Data
        let attachment: PlannerAttachment
        var priority: Priority
        var aliases = Set<String>()

        var png: Data? {
            let image = attachment.encoded
            return image.format == "png" ? image.data : nil
        }
    }

    private(set) var pictures: [Picture] = []
    private(set) var aliases: [String: String] = [:]

    mutating func save(_ page: TaskPage, priority: Priority, delegated: Bool, prior: String?) {
        let id = page.frame.observation
        let digest = page.frame.digest
        // Only associate a citation with pixels read from this observation.
        // The local tool's base64 PNG budget is independent of planner transport.
        guard let data = try? page.png(), delegated || data.count <= 4 << 20 else { return }
        if delegated, let prior {
            if prior != id { aliases[id] = prior }
            return
        }
        if let index = pictures.firstIndex(where: { $0.id == id || (delegated && $0.digest == digest) }) {
            if pictures[index].priority.rawValue < priority.rawValue { pictures[index].priority = priority }
            if pictures[index].id != id { pictures[index].aliases.insert(id) }
            return
        }
        guard makeRoom(for: priority, delegated: delegated) else { return }
        let image = PlannerAttachment(data, compact: delegated)
        pictures.append(Picture(id: id, digest: digest, attachment: image, priority: priority))
    }

    private mutating func makeRoom(for priority: Priority, delegated: Bool) -> Bool {
        // Keep the usual four slots. A comparison can use all four query
        // results plus the requested empty field before a following detail.
        let reserved = pictures.filter { $0.priority == .result || $0.priority == .origin }.count
        let slots = delegated ? max(4, min(6, reserved + 1)) : 4
        if pictures.count >= slots {
            // The blank editor is also recorded in the evidence ledger. During
            // a long read prefer the painted opening, section and current view.
            // Outside a document, keep the editor with its search results.
            let reading = priority == .opening || pictures.contains { $0.priority == .opening }
            let order: [Priority] = reading ? [.ordinary, .origin, .anchor, .opening, .result]
                : [.ordinary, .anchor, .origin, .result]
            for kind in order + [.navigation, .passage] {
                guard let index = pictures.firstIndex(where: { $0.priority == kind }) else { continue }
                if kind.rawValue >= Priority.result.rawValue && priority.rawValue < kind.rawValue { return false }
                if kind == .opening && priority.rawValue < kind.rawValue { return false }
                pictures.remove(at: index)
                break
            }
        }
        return true
    }
}

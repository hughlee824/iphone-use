import Foundation

/// Evidence is grouped by the planner's intended destination. Neither an
/// opening tap nor a field name proves the destination or the value.
struct TaskItems {
    private struct Entry {
        var selection: String
        var origin: String
        var observations: [String] = []

        func context(index: Int) -> TaskReply {
            ["item": index, "selection": selection, "from": origin, "observations": observations]
        }
    }

    let requested: Int?
    let fields: [String]
    let readEntries: Bool
    let deferred: TaskStep?
    private(set) var active = 0
    private var entries: [Int: Entry] = [:]
    private var lists: [String] = []

    init(_ route: TaskRoute, deferred: TaskStep?) {
        requested = route.itemCount
        fields = route.itemFields.isEmpty ? route.terms : route.itemFields
        readEntries = route.readEntries || deferred != nil
        self.deferred = deferred
    }

    mutating func transition(_ step: TaskStep, from observation: String) {
        if step.kind == .query { active = 0; return }
        let position = step.destinationItem ?? (step.kind == .choose ? entries.count + 1 : nil)
        guard let index = position, index >= 0 else { return }
        active = index
        if index > 0, entries[index] == nil {
            entries[index] = Entry(selection: step.text, origin: observation)
        }
    }

    /// A numbered entry or an explicit result choice supplies the intent.
    /// Never infer it from a caption, a change of pixels or a return action.
    func readingAfterEntry(_ step: TaskStep) -> TaskStep? {
        guard readEntries, active > 0, step.destinationItem == active || step.kind == .choose,
              entries[active]?.observations.isEmpty == true else { return nil }
        if let deferred { return deferred }
        return try? TaskStep(["op": "read"], continuous: true)
    }

    mutating func record(_ id: String) {
        if active == 0 {
            if lists.last != id { lists.append(id) }
            return
        }
        if entries[active]?.observations.last != id { entries[active]?.observations.append(id) }
    }

    var context: TaskReply {
        let visits = entries.keys.sorted().compactMap { entries[$0]?.context(index: $0) }
        var result: TaskReply = ["active": active, "listViews": lists, "visits": visits, "autoRead": readEntries]
        result["requested"] = requested
        if !fields.isEmpty { result["fields"] = fields }
        if active == 0 { result["detailRead"] = deferred?.value }
        return result
    }
}

extension TaskEvidence {
    /// Only an explicit request to visit entries binds the scan to those entries.
    /// An ordinary document scan belongs exactly where the planner put it.
    mutating func beginSelection(_ route: TaskRoute, steps: inout [TaskStep]) {
        let specified = route.readEntries || route.itemCount != nil || !route.itemFields.isEmpty
        let scan = steps.last?.kind == .read || steps.last?.kind == .locate
        let unbound = route.target == nil && !route.queries.isEmpty && scan
        let deferred = unbound && specified ? steps.removeLast() : nil
        if specified {
            items = TaskItems(route, deferred: deferred)
        }
    }
}

extension TaskRoute {
    /// The compact request has no executable title. The previous representation
    /// may still carry descriptions in the user's language, never search terms.
    struct VisitIntent {
        var count: Int?
        var fields: [String] = []
        var read = false
    }

    static func unpackSelection(_ input: inout TaskReply) -> VisitIntent {
        guard var choice = input["selection"] as? TaskReply else { return VisitIntent() }
        if choice.count == 1, let number = choice["entries"] as? Int, !isJSONBool(choice["entries"]) {
            let review: TaskReply = ["resultKind": "review", "first": false, "target": NSNull(), "qualifiers": []]
            input["selection"] = review
            return VisitIntent(count: number > 0 ? number : nil, read: true)
        }
        let count = choice.removeValue(forKey: "itemCount") as? Int
        let fields = choice.removeValue(forKey: "itemFields") as? [String] ?? []
        let review = choice["resultKind"] as? String == "review" && choice["target"] is NSNull
        if review {
            // Qualifiers and ordering flags apply to a named row. With no
            // target, the next visual review chooses the entry itself.
            choice["first"] = false
            choice["qualifiers"] = [String]()
        }
        input["selection"] = choice
        return VisitIntent(count: count.flatMap { $0 > 0 ? $0 : nil },
                           fields: fields.compactMap { TaskPlan.text($0) },
                           read: review && (count != nil || !fields.isEmpty))
    }
}

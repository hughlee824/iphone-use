import Foundation

/// Caller intent contains semantic boundaries. Scroll geometry, retries and
/// observation choices belong to the local controller.
struct TaskRoute {
    enum Reading: String { case screen, document, gallery }
    static let keys: Set<String> = [
        "route", "queries", "target", "qualifiers", "first", "live", "reading", "terms", "limit", "before",
        "minimum", "section"
    ]

    var inspectFirst = false
    var routeAfterSelection = false
    var openingPassage = false
    var locatePassage = false
    var lookupIfMissing = false
    var criteria = TaskCriteria()
    var readEntries = false
    var itemCount: Int?
    var itemFields: [String] = []
    var inputGoals: [TaskInputGoal] = []
    let route: [String]
    let queries: [String]
    let target: String?
    let qualifiers: [String]
    let terms: [String]
    let before: String?
    let first: Bool
    let live: Bool
    let reading: Reading
    let limit: Int
    let minimum: Int
    let section: Bool

    init(_ fields: TaskReply) throws {
        let defaultReading = fields["terms"] == nil ? "screen" : "document"
        guard Set(fields.keys).isSubset(of: Self.keys),
              let kind = Reading(rawValue: fields["reading"] as? String ?? defaultReading),
              fields["reading"] == nil || fields["reading"] is String,
              let number = (fields["limit"] ?? (kind == .gallery ? 4 : 11)) as? Int,
              !isJSONBool(fields["limit"]), number > 0,
              let count = (fields["minimum"] ?? 1) as? Int, !isJSONBool(fields["minimum"]), count > 0,
              fields["first"] == nil || isJSONBool(fields["first"]),
              fields["section"] == nil || isJSONBool(fields["section"]),
              fields["live"] == nil || isJSONBool(fields["live"]) else { throw TaskPlan.invalid }
        route = try Self.list(fields["route"])
        queries = try Self.list(fields["queries"])
        qualifiers = try Self.list(fields["qualifiers"])
        terms = try Self.list(fields["terms"])
        target = TaskPlan.text(fields["target"])
        before = fields["before"] as? String == "" ? "" : TaskPlan.text(fields["before"])
        live = fields["live"] as? Bool == true
        first = fields["first"] as? Bool == true
        reading = kind
        limit = number
        minimum = count
        section = fields["section"] as? Bool == true
        guard fields["target"] == nil || target != nil,
              fields["before"] == nil || fields["before"] as? String == "" || before != nil,
              minimum == 1 || (terms.count == 1 && kind == .document),
              !section || (kind == .document && minimum == 1 && !terms.isEmpty),
              (!live && before == nil) || !queries.isEmpty,
              (!first && qualifiers.isEmpty) || target != nil else { throw TaskPlan.invalid }
    }

    private static func list(_ raw: Any?) throws -> [String] {
        guard let values = (raw ?? []) as? [String],
              values.allSatisfy({ TaskPlan.text($0) != nil }) else { throw TaskPlan.invalid }
        return values
    }

    func compile() throws -> [TaskStep] {
        let navigation = try route.map { try TaskStep(["op": "navigate", "text": $0]) }
        var steps = routeAfterSelection ? [] : navigation
        var prior = before
        for (index, term) in queries.enumerated() {
            let goal = inputGoals.indices.contains(index) ? inputGoals[index] : nil
            var query: TaskReply = ["op": "query", "text": term, "submit": !live && goal?.purpose != .filter]
            // A caller-supplied local string list is a rewrite chain. In a
            // delegated route only a refinement inherits an earlier value.
            if goal == nil || goal?.purpose == .refine { query["before"] = prior }
            var step = try TaskStep(query)
            step.inputGoal = goal
            step.lookupIfMissing = lookupIfMissing
            steps.append(step)
            prior = term
        }
        if let target {
            var choice = try TaskStep(["op": "choose", "text": target, "terms": qualifiers, "first": first])
            choice.resultKind = criteria.kind
            choice.stateDetail = criteria.stateDetail && !first && criteria.kind == .named
                && queries.count == 1 && qualifiers.isEmpty && criteria.scopeTitle == nil
            steps.append(choice)
        }
        if routeAfterSelection { steps.append(contentsOf: navigation) }
        if locatePassage, let phrase = terms.first {
            let location: TaskReply = ["op": "locate", "text": phrase,
                                       "terms": Array(terms.dropFirst()), "limit": limit]
            steps.append(try TaskStep(location, continuous: true))
        } else if reading != .screen {
            var read: TaskReply = ["op": reading == .gallery ? "gallery" : "read", "terms": terms, "limit": limit]
            if minimum > 1 { read["minimum"] = minimum }
            if section { read["section"] = true }
            var segment = try TaskStep(read, continuous: true)
            segment.openingPassage = openingPassage
            steps.append(segment)
        }
        return steps
    }
}

extension TaskPlan {
    init(goal: String, app: String?, delegated: Bool, steps: [TaskStep], timing: TaskTiming? = nil) {
        self.goal = goal
        self.app = app
        self.provider = delegated ? .codex : .agent
        self.timing = timing ?? TaskTiming(seconds: TaskTiming.standardTimeout(delegated: delegated))
        self.mayDelegate = delegated
        self.steps = steps
    }
}

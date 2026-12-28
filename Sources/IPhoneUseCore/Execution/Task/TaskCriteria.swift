import Foundation

/// Private intent constraints. They can narrow a search or end a reading
/// segment. None is accepted as an address, an extra query or an action.
struct TaskCriteria {
    enum ResultKind: String { case named, article, images, review }

    var scopeTitle: String?
    var searchLabel: String?
    var scopeType: String?
    static let globalScopes: Set<String> = ["all", "everywhere", "global", "全部", "所有", "全局"]
    var searchScopes: Set<String> {
        var names = Set<String>()
        if let value = searchLabel.flatMap(TaskTarget.scopeKey) { names.insert(value) }
        if scopeTitle != nil, let scopeType { names.insert(TaskString.key(scopeType)) }
        if scopeTitle != nil {
            names.subtract(Self.globalScopes)
        }
        return names
    }
    var idle = false
    var literalInput = false
    var kind: ResultKind = .named
    var headings: [String] = []
    var fields: [String] = []
    var disclosure: String?
    var cues: [String] = []

    static var schema: TaskReply {
        let optional: TaskReply = ["type": ["string", "null"]]
        let list: TaskReply = ["type": "array", "items": ["type": "string"]]
        return ["scopeTitle": optional, "scopeType": optional, "searchLabel": optional, "idle": ["type": "boolean"],
                "literalInput": ["type": "boolean"],
                "resultKind": ["type": "string", "enum": ["named", "article", "images", "review"]] as TaskReply,
                "fields": list, "disclosure": optional, "cues": list]
    }

    init() {}

    init(removing raw: inout TaskReply, goal: String, bounds: String?) throws {
        func label(_ key: String) throws -> String? {
            guard let value = raw.removeValue(forKey: key) else { return nil }
            guard let name = TaskPlan.text(value, max: 160) else { throw TaskPlan.invalid }
            return name
        }
        func list(_ key: String) throws -> [String] {
            guard let items = (raw.removeValue(forKey: key) ?? []) as? [String], items.count <= 8,
                  items.allSatisfy({ TaskPlan.text($0, max: 120) != nil }) else { throw TaskPlan.invalid }
            return items
        }
        let choice = raw.removeValue(forKey: "resultKind") ?? "named"
        let empty = raw.removeValue(forKey: "idle") ?? false
        let literal = raw.removeValue(forKey: "literalInput") ?? false
        guard let value = choice as? String, let kind = ResultKind(rawValue: value),
              isJSONBool(empty), isJSONBool(literal) else { throw TaskPlan.invalid }
        self.kind = kind
        idle = empty as? Bool == true
        literalInput = literal as? Bool == true
        scopeTitle = try label("scopeTitle")
        searchLabel = try label("searchLabel")
        scopeType = try label("scopeType")
        fields = try list("fields")
        cues = try list("cues")
        disclosure = try label("disclosure")
        if let name = scopeTitle, !TaskString.contains(goal, name), !TaskString.contains(bounds ?? "", name) {
            throw TaskPlan.invalid
        }
        if let caption = searchLabel, !TaskTarget.namesSearch(caption) || TaskTarget.sensitive(caption) {
            throw TaskPlan.invalid
        }
        if let title = disclosure, TaskTarget.sensitive(title) || !fields.contains(where: {
            TaskString.key($0) == TaskString.key(title)
        }) { disclosure = nil }
    }

    func applies(to step: TaskStep) -> Bool {
        guard step.kind == .read, step.section, !headings.isEmpty else { return false }
        let expected = Set(headings.map(TaskString.key))
        return step.terms.allSatisfy { expected.contains(TaskString.key($0)) }
    }

    var context: TaskReply {
        var result: TaskReply = ["fields": fields, "cues": cues, "resultKind": kind.rawValue]
        result["disclosure"] = disclosure
        result["headings"] = headings
        result["scopeTitle"] = scopeTitle
        result["scopeType"] = scopeType
        result["searchLabel"] = searchLabel
        if literalInput { result["literalInput"] = true }
        return result
    }
}

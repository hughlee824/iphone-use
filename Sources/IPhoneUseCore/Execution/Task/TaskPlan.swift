import Foundation

/// The caller supplies permission and intent. On-screen text never extends either.
/// A plan contains no reusable coordinates, element handles or executable code.
struct TaskPlan {
    enum Provider: String { case auto, agent, codex }

    let goal: String
    let app: String?
    let provider: Provider
    let mayDelegate: Bool
    let steps: [TaskStep]

    static var invalid: IPhoneUseError {
        IPhoneUseError("invalid_task", "Use a goal and up to eight bounded read-only steps, or opt into codex")
    }

    init(_ data: Data) throws {
        guard data.count <= 65_536, let value = try? jsonObject(data),
              Set(value.keys).isSubset(of: ["goal", "app", "provider", "steps", "allowCodex"]),
              let provider = Provider(rawValue: (value["provider"] ?? "auto") as? String ?? ""),
              let goal = Self.text(value["goal"], max: 4096),
              value["app"] == nil || Self.text(value["app"], max: 255) != nil,
              let steps = (value["steps"] ?? []) as? [[String: Any]], steps.count <= 8,
              value["allowCodex"] == nil || (isJSONBool(value["allowCodex"]) && provider == .auto),
              !steps.isEmpty || provider == .codex || value["allowCodex"] as? Bool == true else { throw Self.invalid }
        self.provider = provider
        self.mayDelegate = provider == .codex || value["allowCodex"] as? Bool == true
        self.goal = goal
        self.app = value["app"] as? String
        self.steps = try steps.map { try TaskStep($0) }
    }

    static func descriptionText(_ raw: Any?) -> String? {
        let forbidden = CharacterSet.controlCharacters.subtracting(CharacterSet(charactersIn: "\t\n\r"))
        guard let value = raw as? String, value.utf8.count <= 4096,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.rangeOfCharacter(from: forbidden) == nil else { return nil }
        return value
    }

    static func text(_ raw: Any?, max: Int = 240) -> String? {
        guard let value = raw as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.utf8.count <= max, value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return value
    }
}

struct TaskStep {
    enum Kind: String, CaseIterable { case navigate, query, choose, find, read, gallery, select, point, refresh }

    let kind: Kind
    let text: String
    let terms: [String]
    let limit: Int
    let minimum: Int
    let section: Bool
    let locator: TaskLocator?
    let before: String?
    let first: Bool
    let upward: Bool
    let submit: Bool
    // Internal planning detail, never accepted in public step JSON.
    var resultKind: TaskCriteria.ResultKind = .named
    var openingPassage = false

    var value: [String: Any] {
        var result: [String: Any] = ["op": kind.rawValue]
        if !text.isEmpty { result["text"] = text }
        if !terms.isEmpty { result["terms"] = terms }
        if limit > 0 { result["limit"] = limit }
        if minimum > 1 { result["minimum"] = minimum }
        if section { result["section"] = true }
        if let locator { result["x"] = locator.point.x; result["y"] = locator.point.y }
        if first { result["first"] = true }
        if upward { result["direction"] = "up" }
        if !submit { result["submit"] = false }
        result["before"] = before
        return result
    }

    init(_ raw: [String: Any], continuous: Bool = false, selection: Bool = false, reviewed: Bool = false) throws {
        let section = raw["section"] as? Bool == true
        guard let kind = Kind(rawValue: raw["op"] as? String ?? ""),
              Set(raw.keys).isSubset(of: continuous ? kind.continuousFields : kind.fields),
              raw["section"] == nil || isJSONBool(raw["section"]),
              let minimum = (raw["minimum"] ?? 1) as? Int, !isJSONBool(raw["minimum"]), (1...8).contains(minimum),
              let terms = (raw["terms"] ?? []) as? [String], terms.count <= 10,
              terms.allSatisfy({ TaskPlan.text($0) != nil }), minimum == 1 || terms.count == 1,
              !section || (minimum == 1 && !terms.isEmpty),
              let text = TaskPlan.text(raw["text"] ?? (kind.fields.contains("text") ? "" : "-")),
              let limit = (raw["limit"] ?? kind.defaultLimit) as? Int,
              !kind.fields.contains("limit") || (1...(continuous ? 12 : 6)).contains(limit),
              !kind.fields.contains("limit") || !isJSONBool(raw["limit"]),
              raw["before"] == nil || TaskPlan.text(raw["before"]) != nil,
              ["up", "down"].contains((raw["direction"] ?? "down") as? String ?? ""),
              raw["submit"] == nil || isJSONBool(raw["submit"]),
              raw["first"] == nil || isJSONBool(raw["first"]) else { throw TaskPlan.invalid }
        if [.point, .refresh].contains(kind), !selection { throw TaskPlan.invalid }
        locator = kind == .point ? try TaskLocator(raw, caption: text, reviewed: reviewed) : nil
        if kind == .select {
            guard selection, (try? ObservationReference(text))?.node != nil else { throw TaskPlan.invalid }
        }
        self.kind = kind
        self.terms = terms
        self.limit = limit
        self.minimum = minimum
        self.section = section
        self.text = kind.fields.contains("text") ? text : ""
        self.before = raw["before"] as? String
        self.first = raw["first"] as? Bool == true
        self.upward = raw["direction"] as? String == "up"
        self.submit = raw["submit"] as? Bool != false
    }
}

extension TaskStep.Kind {
    var continuousFields: Set<String> {
        self == .read ? fields.union(["minimum", "section"]) : fields
    }

    var fields: Set<String> {
        switch self {
        case .navigate, .select: ["op", "text"]
        case .point: ["op", "text", "x", "y"]
        case .refresh: ["op"]
        case .query: ["op", "text", "before", "submit"]
        case .choose: ["op", "text", "terms", "first"]
        case .find: ["op", "text", "limit", "direction"]
        case .read: ["op", "terms", "limit", "direction"]
        case .gallery: ["op", "terms", "limit"]
        }
    }
    var defaultLimit: Int { fields.contains("limit") ? 2 : 0 }
}

func isJSONBool(_ value: Any?) -> Bool {
    guard let number = value as? NSNumber else { return false }
    return CFGetTypeID(number) == CFBooleanGetTypeID()
}

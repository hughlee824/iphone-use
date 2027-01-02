import Foundation

/// Only a caller or planner can supply commands. Screen content cannot
/// authorize an action. A selection belongs to the named observation.
struct TaskPlan {
    enum Provider: String { case auto, agent, codex }

    let goal: String
    let app: String?
    let provider: Provider
    let mayDelegate: Bool
    let timing: TaskTiming
    let steps: [TaskStep]

    static var invalid: IPhoneUseError {
        IPhoneUseError("invalid_task", "Use a goal and read-only steps, or opt into codex")
    }

    init(_ data: Data) throws {
        guard data.count <= 65_536, let value = try? jsonObject(data),
              Set(value.keys).isSubset(of: ["goal", "app", "provider", "steps", "allowCodex", "timeoutSeconds"]),
              let provider = Provider(rawValue: (value["provider"] ?? "auto") as? String ?? ""),
              let goal = Self.text(value["goal"], max: 4096),
              value["app"] == nil || Self.text(value["app"], max: 255) != nil,
              let steps = (value["steps"] ?? []) as? [[String: Any]],
              value["allowCodex"] == nil || (isJSONBool(value["allowCodex"]) && provider == .auto),
              !steps.isEmpty || provider == .codex || value["allowCodex"] as? Bool == true else { throw Self.invalid }
        self.provider = provider
        self.mayDelegate = provider == .codex || value["allowCodex"] as? Bool == true
        timing = try TaskTiming(delegated: mayDelegate, requested: value["timeoutSeconds"])
        self.goal = goal
        self.app = value["app"] as? String
        self.steps = try steps.map { try TaskStep($0) }
    }

    static func descriptionText(_ raw: Any?) -> String? {
        text(raw, max: 4096, multiline: true)
    }

    // Foundation's controlCharacters also contains Unicode format scalars (Cf).
    // Keep joiners in words and emoji intact from the goal through to the device.
    static func text(_ raw: Any?, max: Int = TextInput.maximumBytes, multiline: Bool = false) -> String? {
        guard let value = raw as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.utf8.count <= max, value.unicodeScalars.allSatisfy({
                  $0.properties.generalCategory != .control || (multiline && ($0 == "\t" || $0 == "\n" || $0 == "\r"))
              }) else { return nil }
        return value
    }
}

struct TaskStep {
    enum Kind: String, CaseIterable {
        case navigate, query, choose, find, locate, read, gallery, select, point, refresh
        case type, press, doubleTap = "double-tap", longPress = "long-press", swipe, pinch
    }

    let kind: Kind
    let command: StandardCommand?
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
    // Keep the picture with this one decision, even across an inserted correction.
    var pointSource: TaskPage?
    var selectedFrom: TaskFrame?
    var resultKind: TaskCriteria.ResultKind = .named
    var openingPassage = false
    var locatingPassage = false
    var lookupIfMissing = false
    var stateDetail = false
    var inputGoal: TaskInputGoal?
    var inputIndex: Int?
    // A planner's grouping hint. Never an AX reference or tap address.
    var destinationItem: Int?

    var value: [String: Any] {
        var result = command?.fields ?? [:]
        result["op"] = kind.rawValue
        if !text.isEmpty { result["text"] = text }
        if !terms.isEmpty { result["terms"] = terms }
        if limit > 0 { result["limit"] = limit }
        if minimum > 1 { result["minimum"] = minimum }
        if section { result["section"] = true }
        if let locator { result["x"] = locator.point.x; result["y"] = locator.point.y }
        if first { result["first"] = true }
        if upward { result["direction"] = "up" }
        if !submit { result["submit"] = false }
        result["item"] = destinationItem
        result["input"] = inputGoal?.index
        result["before"] = before
        return result
    }

    private init(_ kind: Kind, command: StandardCommand) {
        self.kind = kind
        self.command = command
        text = command.fields["text"] as? String ?? ""
        terms = []
        limit = 0
        minimum = 1
        section = false
        locator = nil
        before = nil
        first = false
        upward = false
        submit = true
    }

    init(_ raw: [String: Any], continuous: Bool = false) throws {
        guard let kind = Kind(rawValue: raw["op"] as? String ?? "") else { throw TaskPlan.invalid }
        if let operation = kind.operation {
            self = try TaskStep(kind, command: StandardCommand(operation, step: raw))
            return
        }
        let section = raw["section"] as? Bool == true
        let before = raw["before"] as? String == "" ? "" : TaskPlan.text(raw["before"])
        guard Set(raw.keys).isSubset(of: continuous ? kind.continuousFields : kind.fields),
              raw["section"] == nil || isJSONBool(raw["section"]),
              let minimum = (raw["minimum"] ?? 1) as? Int, !isJSONBool(raw["minimum"]), minimum > 0,
              let terms = (raw["terms"] ?? []) as? [String],
              terms.allSatisfy({ TaskPlan.text($0) != nil }), minimum == 1 || terms.count == 1,
              !section || (minimum == 1 && !terms.isEmpty),
              let text = kind == .point ? ((raw["text"] ?? "") as? String)
                : TaskPlan.text(raw["text"] ?? (kind.fields.contains("text") ? "" : "-")),
              let limit = (raw["limit"] ?? kind.defaultLimit) as? Int,
              !kind.fields.contains("limit") || limit > 0,
              !kind.fields.contains("limit") || !isJSONBool(raw["limit"]),
              raw["before"] == nil || raw["before"] as? String == "" || before != nil,
              ["up", "down"].contains((raw["direction"] ?? "down") as? String ?? ""),
              raw["submit"] == nil || isJSONBool(raw["submit"]),
              raw["first"] == nil || isJSONBool(raw["first"]) else { throw TaskPlan.invalid }
        locator = kind == .point ? try TaskLocator(raw, caption: text) : nil
        if kind == .select {
            guard (try? ObservationReference(text))?.node != nil else { throw TaskPlan.invalid }
        }
        self.kind = kind
        self.command = nil
        self.terms = terms
        self.limit = limit
        self.minimum = minimum
        self.section = section
        self.text = kind.fields.contains("text") ? text : ""
        self.before = before
        self.first = raw["first"] as? Bool == true
        self.upward = raw["direction"] as? String == "up"
        self.submit = raw["submit"] as? Bool != false
    }
}

extension TaskStep.Kind {
    var operation: StandardOperation? { StandardOperation(rawValue: rawValue) }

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
        case .locate: ["op", "text", "terms", "limit"]
        case .read: ["op", "terms", "limit", "direction"]
        case .gallery: ["op", "terms", "limit"]
        case .type, .press, .swipe, .doubleTap, .longPress, .pinch: (operation?.fields ?? []).union(["op"])
        }
    }
    var defaultLimit: Int { fields.contains("limit") ? 2 : 0 }
}

func isJSONBool(_ value: Any?) -> Bool {
    guard let number = value as? NSNumber else { return false }
    return CFGetTypeID(number) == CFBooleanGetTypeID()
}

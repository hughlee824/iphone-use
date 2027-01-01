import Foundation

/// A batch is an ordered sequence. An optional wait is part of its tap.
struct BatchPlan {
    enum Step {
        case edit(field: String, mode: String, text: String)
        case tap(CGPoint, until: String?)
        case wait(String)
        case find(container: String, label: String)
    }

    let steps: [Step]

    static var invalid: IPhoneUseError {
        IPhoneUseError("invalid_batch", "Use type, tap, wait or find in a nonempty array")
    }

    init(_ data: Data) throws {
        guard data.count <= 65536, let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !items.isEmpty else { throw Self.invalid }
        steps = try items.map(Self.step)
    }

    private static func step(_ item: [String: Any]) throws -> Step {
        switch item["op"] as? String {
        case "type":
            guard item.count == 4, let before = item["before"] as? String,
                  let text = item["text"] as? String, text.utf8.count <= TextInput.maximumBytes else { throw invalid }
            return .edit(field: try element(item["field"]), mode: before.isEmpty ? "insert" : "replace", text: text)
        case "find":
            guard item.count == 3 else { throw invalid }
            return .find(container: try element(item["container"]), label: try label(item["label"]))
        case "tap":
            guard item.count == (item["until"] == nil ? 3 : 4), let column = ActionRequest.number(item["x"]),
                  let row = ActionRequest.number(item["y"]) else { throw invalid }
            return .tap(CGPoint(x: column, y: row), until: try item["until"].map(label))
        case "wait":
            guard item.count == 2 else { throw invalid }
            return .wait(try label(item["label"]))
        default: throw invalid
        }
    }

    private static func element(_ raw: Any?) throws -> String {
        guard let ref = raw as? String,
            ref.range(of: #"^e[1-9][0-9]*\z"#, options: .regularExpression) != nil else { throw invalid }
        return ref
    }

    private static func label(_ raw: Any?) throws -> String {
        guard let value = raw as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !value.utf8.contains(0) else { throw invalid }
        return value
    }
}

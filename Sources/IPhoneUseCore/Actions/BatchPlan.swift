import Foundation

// Parse and validate the entire request before the first side effect. No branching,
// arbitrary shell commands, confirmation keys or touches on future observations.
enum BatchPlan {
    struct Edit {
        let field: String
        let before: String
        let text: String
        var mode: String { before.isEmpty ? "insert" : "replace" }
    }

    case edit([Edit])
    case watch(tap: CGPoint?, labels: [String])
    case find(container: String, label: String)

    static var invalid: IPhoneUseError {
        IPhoneUseError("invalid_batch", "Use 1–8 distinct editor changes, waits, one tap with waits, or one find")
    }

    init(_ data: Data) throws {
        guard data.count <= 65536, String(data: data, encoding: .utf8) != nil,
            let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
            (1...8).contains(items.count), let first = items.first else { throw Self.invalid }
        switch first["op"] as? String {
        case "type":
            let edits = try items.map(Self.editItem)
            guard Set(edits.map(\.field)).count == edits.count else { throw Self.invalid }
            self = .edit(edits)
        case "find":
            guard items.count == 1, first.count == 3 else { throw Self.invalid }
            self = .find(container: try Self.element(first["container"]), label: try Self.label(first["label"]))
        case "tap":
            guard first.count == 4, let pointX = ActionRequest.number(first["x"]),
                let pointY = ActionRequest.number(first["y"]) else { throw Self.invalid }
            self = .watch(tap: CGPoint(x: pointX, y: pointY),
                          labels: try [Self.label(first["until"])] + items.dropFirst().map(Self.waitLabel))
        case "wait": self = .watch(tap: nil, labels: try items.map(Self.waitLabel))
        default: throw Self.invalid
        }
    }

    private static func element(_ raw: Any?) throws -> String {
        guard let ref = raw as? String,
            ref.range(of: #"^e[1-9][0-9]*\z"#, options: .regularExpression) != nil else { throw invalid }
        return ref
    }

    private static func waitLabel(_ item: [String: Any]) throws -> String {
        guard item.count == 2, item["op"] as? String == "wait" else { throw invalid }
        return try label(item["label"])
    }

    private static func label(_ raw: Any?) throws -> String {
        guard let value = raw as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !value.utf8.contains(0) else { throw invalid }
        return value
    }

    private static func editItem(_ item: [String: Any]) throws -> Edit {
        guard item.count == 4, item["op"] as? String == "type", let before = item["before"] as? String,
            let text = item["text"] as? String, !before.utf8.contains(0), !text.isEmpty,
            !text.contains(where: \.isNewline), !text.utf8.elementsEqual(before.utf8) else { throw invalid }
        let edit = Edit(field: try element(item["field"]), before: before, text: text)
        _ = try NativeTextInput(text: text, mode: edit.mode)
        return edit
    }
}

import Foundation

/// A batch is an ordered sequence. An optional wait is part of its tap.
struct BatchPlan {
    enum Touch {
        case element(String)
        case point(CGPoint)
    }

    enum Step {
        case type(mode: String, text: String)
        case tap(Touch, until: String?)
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
            guard item.keys.allSatisfy({ ["op", "mode", "text"].contains($0) }) else { throw invalid }
            var fields = item
            fields["mode"] = item["mode"] ?? "insert"
            let request = ActionRequest(operation: "type", request: fields, allowScreenText: true)
            let (mode, text) = try request.parsedText(touchPaste: false)
            return .type(mode: mode, text: text)
        case "find":
            guard item.count == 3 else { throw invalid }
            return .find(container: try element(item["container"]), label: try label(item["label"]))
        case "tap":
            let until = try item["until"].map(label)
            let count = item.count - (until == nil ? 0 : 1)
            if count == 2 { return .tap(.element(try element(item["target"])), until: until) }
            guard count == 3, let column = ActionRequest.number(item["x"]),
                  let row = ActionRequest.number(item["y"]) else { throw invalid }
            return .tap(.point(CGPoint(x: column, y: row)), until: until)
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

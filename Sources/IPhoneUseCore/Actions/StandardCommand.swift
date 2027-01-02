import Foundation

/// In-app primitives shared by the Standard host, batches and task plans.
/// A tap may also use a plan-specific address (eN, select or point).
enum StandardOperation: String, CaseIterable {
    case tap, doubleTap = "double-tap", longPress = "long-press", swipe, pinch, type, press

    static let modes = ["insert", "replace", "append"]
    static let keys = NativePressKey.allCases.map(\.rawValue)

    var keyboard: Bool { self == .type || self == .press }

    var required: Set<String> {
        switch self {
        case .type: ["text"]
        case .press: ["key"]
        case .tap, .doubleTap, .longPress: ["x", "y"]
        case .swipe: ["fromX", "fromY", "toX", "toY"]
        case .pinch: ["x", "y", "fromDistance", "toDistance"]
        }
    }

    var fields: Set<String> {
        switch self {
        case .type: required.union(["mode"])
        case .longPress, .pinch: required.union(["duration"])
        case .swipe: required.union(["velocity", "pressDuration", "holdDuration"])
        default: required
        }
    }
}

/// A literal command carries no AX target, inferred focus or cached observation.
/// Bind to the current observation only when its turn comes in the queue.
struct StandardCommand {
    let operation: StandardOperation
    let fields: [String: Any]

    init(_ operation: StandardOperation, step: [String: Any]) throws {
        self.operation = operation
        var args = step
        args.removeValue(forKey: "op")
        let names = Set(args.keys)
        guard operation.required.isSubset(of: names), names.isSubset(of: operation.fields) else {
            throw IPhoneUseError("invalid_action", "Use the fields for \(operation.rawValue)")
        }
        if operation == .type, args["mode"] == nil { args["mode"] = "insert" }
        let request = ActionRequest(operation: operation.rawValue, request: args, allowScreenText: true)
        if operation.keyboard {
            var input: [String: Any] = [:]
            try request.textFields(touchPaste: false, fields: &input)
            try request.pressFields(fields: &input)
            fields = input
        } else {
            fields = try args.mapValues {
                guard let value = ActionRequest.number($0) else {
                    throw IPhoneUseError("invalid_coordinates", "Use finite screen points and motion values")
                }
                return value
            }
        }
    }
}

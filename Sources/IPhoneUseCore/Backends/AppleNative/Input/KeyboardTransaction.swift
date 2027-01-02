import Foundation

/// Count the work inside an edit without recording text, labels or key codes.
/// Planning, dispatch and restoration are disjoint. Reads and selectors are
/// nested measurements and should not be added to those phase durations.
final class KeyboardTransaction {
    enum Phase: String {
        case planning, dispatch, restoration, layout, menu, selection, recovery
    }
    private var totals = [String: Double]()
    private var counts = [String: Int]()
    var reusedLayout = false
    var preparationMs: Double?
    var registered: Bool?

    func time<Value>(_ phase: Phase, _ body: () throws -> Value) rethrows -> Value {
        let start = ProcessInfo.processInfo.systemUptime
        defer {
            let duration = ProcessInfo.processInfo.systemUptime - start
            totals[phase.rawValue, default: 0] += duration * 1000
            counts[phase.rawValue, default: 0] += 1
        }
        return try body()
    }

    var receipt: [String: Any] {
        var result: [String: Any] = ["durationsMs": totals, "counts": counts, "reusedLayout": reusedLayout]
        result["preparationMs"] = preparationMs
        result["registered"] = registered
        return result
    }

    func finish(_ session: NativeKeyboardSession?, canSend: Bool, facts: inout [String: Any]) {
        if let session {
            facts["inputSource"] = time(.restoration) { session.finish(canSend: canSend) }
        }
        facts["keyboardTransaction"] = receipt
    }
}

extension NativeKeyboardSession.State {
    /// Physical key labels describe the layout even when the editor is
    /// covered or AX did not expose its responder. This never creates one.
    static func layout(_ nodes: [AXNode], editor: NativeTextResponder?,
                       selection: Range<Int>? = nil) -> Self {
        let focus = AXNode.keyboardFocus(in: nodes)
        let owner = editor?.pid ?? focus?.confirmedLocalProcessID ?? nodes.first?.confirmedLocalProcessID
        let keys = owner.map { SystemKeyboard.keyLabels(nodes, owner: $0) } ?? []
        let layout = SystemKeyboard.Layout(keys: keys, role: editor?.role ?? focus?.role ?? "")
        return Self(source: .visible(keys: keys), multiline: layout.lineBreak,
                    space: editor?.space(in: nodes, selection: selection))
    }
}

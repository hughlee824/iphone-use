import Foundation

extension AXNode {
    static func keyboardFocus(in nodes: [AXNode]) -> AXNode? {
        let focused = nodes.filter { $0.attributes["keyboardFocus"] as? Bool == true }
        return focused.count == 1 ? focused.first : nil
    }

    // Process membership can be available even when there is no object ID.
    // The caller decides whether it needs explicit proof of a local owner.
    private var nativeElement: (pid: Int, objectID: String?)? {
        guard let token = attributes["nativeElement"] as? [String: Any],
              let pid = token["pid"] as? Int, pid > 0 else { return nil }
        return (pid, token["objectID"] as? String)
    }

    var nativeProcessID: Int? { nativeElement?.pid }

    var processIDUnlessExternal: Int? {
        attributes["externalProcessReference"] as? Bool == true ? nil : nativeProcessID
    }

    var confirmedLocalProcessID: Int? {
        attributes["externalProcessReference"] as? Bool == false ? nativeProcessID : nil
    }

    struct NativeObject {
        let pid: Int
        let objectID: String
        let number: UInt64
    }

    // Batch aliases use the numeric ID. Task bindings keep the original
    // spelling. Neither representation establishes visibility or ownership.
    var nativeObject: NativeObject? {
        guard let token = nativeElement, let raw = token.objectID, let number = UInt64(raw), number > 0 else {
            return nil
        }
        return NativeObject(pid: token.pid, objectID: raw, number: number)
    }
}

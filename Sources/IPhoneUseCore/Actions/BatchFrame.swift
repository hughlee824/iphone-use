import Foundation
import IPhoneUseRunnerSupport

// A value projection of the *current* in-memory observation. Never reconstruct a
// target from a file, or turn a label into a touch. Object IDs are lease-local.
struct BatchElement: Codable {
    let ref: String
    let parent: String?
    let role: String
    let label: String
    let value: String?
    let rect: ScreenRect?
    let identity: String?
    let focused: Bool
}

struct BatchFrame: Codable {
    let observation: String
    let screen: ScreenRect
    let elements: [BatchElement]
    var context: String = ""
    var stable = true

    static func matchesExpectedText(_ expected: String?, in nodes: [AXNode]) -> Bool {
        guard let expected else { return true }
        guard let node = AXNode.keyboardFocus(in: nodes) else { return false }
        let state = node.attributes["textState"] as? String
        if expected.isEmpty { return state == "empty" }
        return state == "nonempty" && (node.value as? String)?.utf8.elementsEqual(expected.utf8) == true
    }

    static func project(_ capture: CapturedObservation, observation: String) throws -> Self {
        let metadata = capture.metadata
        guard metadata["backend"] as? String == "apple-native",
            metadata["axStatus"] as? String == "available", metadata["sourceTruncated"] as? Bool == false,
            let cleanup = metadata["axCleanup"] as? [String: Any],
            let lease = (cleanup["connectionLease"] as? [String: Any])?["generation"] as? String,
            UUID(uuidString: lease) != nil,
            let bundle = metadata["axApplicationBundleId"] as? String, !bundle.isEmpty,
            let display = metadata["displayID"] as? UInt64, let rotation = metadata["displayRotation"] as? String,
            let raw = metadata["screenContext"] as? [String: Any],
            let geometry = try? JSONDecoder().decode(ScreenContext.self, from: jsonData(raw)), geometry.valid,
            geometry.scope == geometry.screen,
            !capture.nodes.contains(where: { $0.attributes["candidateVisibilityUnknown"] as? Bool == true })
        else { throw IPhoneUseError("batch_context_unavailable", "Need a complete Standard foreground snapshot") }
        let context = quoted([bundle, lease, String(display), metadata["displayUniqueID"] as? String ?? "",
                              rotation, String(geometry.orientation)])
        let projection = BatchProjection(nodes: capture.nodes, screen: geometry.screen.cgRect)
        return Self(observation: observation, screen: geometry.screen,
                    elements: capture.nodes.map(projection.element), context: context,
                    stable: capture.stabilityReceipt.map { $0["stable"] as? Bool == true } ?? true)
    }
}

private struct BatchProjection {
    let screen: ScreenRect
    let layout: AXListContext
    let identities: [String: Int]
    let focused: Int?

    init(nodes: [AXNode], screen: CGRect) {
        self.screen = ScreenRect(screen)
        let selected = Set(nodes.indices.filter { nodes[$0].attributes["visible"] as? Bool == true })
        layout = AXListContext(nodes, selected: selected, screen: screen)
        identities = nodes.compactMap(Self.key).reduce(into: [:]) { $0[$1, default: 0] += 1 }
        focused = AXNode.keyboardFocus(in: nodes)?.index
    }

    private static func key(_ node: AXNode) -> String? {
        node.nativeObject.map { "\($0.pid)/\($0.number)" }
    }

    func element(_ node: AXNode) -> BatchElement {
        let rect = NativeTextResponder.rect(node)
        let container = ["table", "collection_view", "scroll_view"].contains(node.role)
        let visible = node.attributes["visible"] as? Bool
        let exposed = !layout.hidden[node.index] && !layout.unlocatedRow[node.index]
            && (visible == true || (container && visible == nil))
            && rect.map { !$0.isEmpty && (container || layout.bounds[node.index].contains($0)) } == true
        var identity: String?
        if exposed, let key = Self.key(node), identities[key] == 1,
            node.attributes["attributeSource"] as? String == "axp-native-snapshot",
            node.attributes["externalProcessReference"] as? Bool != true, node.enabled != false {
            identity = quoted([key, node.role, node.identifier])
        }
        let editor = ["text_field", "text_view", "search_field"].contains(node.role)
        let state = node.attributes["textState"] as? String
        let empty = state == "empty"
        let readable = focused != node.index || state == "nonempty" || empty
        let value = editor && exposed && readable ? (empty ? "" : node.value as? String) : nil
        // A clipped or unlocated visible control cannot be treated as a clear swipe path.
        let obstruction = visible == true && !exposed
        return BatchElement(ref: node.ref, parent: node.parent.map { "e\($0 + 1)" },
                            role: obstruction ? "obstruction" : node.role,
                            label: exposed && visible == true ? node.label : "", value: value,
                            rect: obstruction ? (rect.map(ScreenRect.init) ?? screen)
                                : (exposed ? rect.map(ScreenRect.init) : nil), identity: identity,
                            focused: focused == node.index)
    }
}

extension HostRequestExecution {
    // Project the same stored frame under the device queue. Missing or oversized projections
    // fall back to batch-inspect. No follow-up device observation is necessary.
    func attachBatchFrame() {
        guard request["includeBatchFrame"] as? Bool == true, config.backend == "apple-native",
              let current = observations.currentID, let entry = observations.entries.last,
              current == entry.id, let result = response["result"] as? [String: Any],
              result[operation == "observe" ? "observation" : "afterObservationID"] as? String == current,
              let frame = try? BatchFrame.project(entry.capture, observation: current),
              let data = try? JSONEncoder().encode(frame), data.count <= 512 * 1024 else { return }
        response["batchFrame"] = try? jsonObject(data)
    }

    func inspectBatch() throws {
        guard config.backend == "apple-native",
            let current = observations.currentID, request["reference"] as? String == current,
            let entry = observations.entries.last, entry.id == current else {
            throw IPhoneUseError("stale_reference", "Use the current Standard observation")
        }
        if let checkpoint = request["taskCheckpoint"] as? [String: Any] {
            response["ticket"] = try observations.checkpoint(checkpoint, on: current)
            return
        }
        if let ticket = request["taskTicket"] as? String {
            response["taskState"] = try observations.resume(ticket, on: current)
            return
        }
        if request["includeTaskFrame"] as? Bool == true {
            response["taskFrame"] = try taskFrame(entry)
        } else {
            let frame = try BatchFrame.project(entry.capture, observation: current)
            response["frame"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(frame))
        }
        if request["includeObservation"] as? Bool == true {
            response["result"] = observations.result(entry, detail: nil)
        }
    }
}

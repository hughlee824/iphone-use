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
            let display = metadata["displayID"] as? UInt64, let rotation = metadata["displayRotation"] as? String,
            let raw = metadata["screenContext"] as? [String: Any],
            let geometry = try? JSONDecoder().decode(ScreenContext.self, from: jsonData(raw)), geometry.valid
        else { throw IPhoneUseError("batch_context_unavailable", "Need a Standard display") }
        let context = quoted([String(display), metadata["displayUniqueID"] as? String ?? "",
                              rotation, String(geometry.orientation)])
        let cleanup = metadata["axCleanup"] as? [String: Any]
        let lease = (cleanup?["connectionLease"] as? [String: Any])?["generation"] as? String
        let projection = BatchProjection(lease: lease.flatMap(UUID.init(uuidString:)), screen: geometry.screen.cgRect)
        return Self(observation: observation, screen: geometry.screen,
                    elements: capture.nodes.map(projection.element), context: context,
                    stable: capture.stabilityReceipt.map { $0["stable"] as? Bool == true } ?? true)
    }
}

private struct BatchProjection {
    let lease: UUID?
    let screen: CGRect

    func element(_ node: AXNode) -> BatchElement {
        let rect = NativeTextResponder.rect(node)?.intersection(screen)
        let visible = node.attributes["visible"] as? Bool != false && rect?.isEmpty == false
        var identity: String?
        if let lease, let object = node.nativeObject {
            identity = "\(lease)/\(object.pid)/\(object.number)"
        }
        let value: String?
        switch node.attributes["textState"] as? String {
        case "empty": value = ""
        case "nonempty": value = node.value as? String
        default: value = nil
        }
        return BatchElement(ref: node.ref, parent: node.parent.map { "e\($0 + 1)" },
                            role: node.role, label: visible ? node.label : "", value: visible ? value : nil,
                            rect: visible ? rect.map(ScreenRect.init) : nil, identity: identity,
                            focused: node.attributes["keyboardFocus"] as? Bool == true)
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
            if request["includeTaskFrame"] as? Bool != true { return }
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

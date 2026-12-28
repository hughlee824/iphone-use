import Foundation

// A point read can corroborate a button from the current observation. Never
// adopt a new target from the reply, including after a worker reconnect.
struct NativeTapButton {
    let point: CGPoint
    private let lease: String
    private let pid: Int
    private let objectID: String
    private let attributes: [String: Any]

    init?(_ source: CapturedObservation, point: CGPoint) {
        let metadata = source.metadata
        guard metadata["axStatus"] as? String == "available", metadata["sourceTruncated"] as? Bool != true,
            metadata["displayRotation"] as? String == "rot0", metadata["nativeRotation"] as? String == "rot0",
            let cleanup = metadata["axCleanup"] as? [String: Any],
            let lease = Self.generation(cleanup),
            let bundle = metadata["axApplicationBundleId"] as? String, !bundle.isEmpty else { return nil }
        guard let node = Self.uniqueButton(source.nodes, at: point), node.enabled != false,
            !AXPresentationTraits(node).contains(.notEnabled),
            !node.label.isEmpty || !node.identifier.isEmpty,
            node.attributes["attributeSource"] as? String == "axp-native-snapshot",
            node.attributes["externalProcessReference"] as? Bool != true,
            let token = node.attributes["nativeElement"] as? [String: Any],
            token["application"] as? Bool == false, let pid = token["pid"] as? Int, pid > 0,
            let objectID = token["objectID"] as? String, let number = UInt64(objectID), number > 0,
            let attributes = node.attributes["nativeAttributes"] as? [String: Any],
            attributes["3003"] as? String == bundle, attributes["2025"] as? Bool == true,
            let frame = attributes["2003"] as? [String: Any], AXPSnapshot.rect(frame) == NativeTextResponder.rect(node)
        else { return nil }
        self.point = point
        self.lease = lease
        self.pid = pid
        self.objectID = objectID
        self.attributes = attributes
    }

    private static func uniqueButton(_ nodes: [AXNode], at point: CGPoint) -> AXNode? {
        let hits = nodes.filter {
            $0.attributes["visible"] as? Bool != false
                && ($0.role == "button" || AXPresentationTraits($0).contains(.button))
                && NativeTextResponder.rect($0)?.contains(point) == true
        }
        let confirmed = hits.filter { $0.attributes["visible"] as? Bool == true }
        guard let target = confirmed.first, AXPresentationTraits(target).contains(.button),
              confirmed.dropFirst().allSatisfy({ sameButton(target, $0) }) else { return nil }
        if hits.count == confirmed.count { return target }

        // AX can retain the tree behind a presented sheet. Ignore an unqueried
        // button only in a separate subtree of the same window with no active
        // candidates. A nested control (e.g. a row's Info button) still vetoes.
        func branch(_ node: AXNode) -> Int? {
            var child = node.index
            while nodes.indices.contains(child), let parent = nodes[child].parent, parent >= 0, parent < child {
                if nodes[parent].role == "window" { return child }
                child = parent
            }
            return nil
        }
        guard let foreground = branch(target), let window = nodes[foreground].parent else { return nil }
        let active = Set(nodes.lazy.filter {
            $0.attributes["visible"] as? Bool == true || $0.attributes["candidateVisibilityUnknown"] as? Bool == true
        }.compactMap(branch))
        for hit in hits where hit.attributes["visible"] as? Bool != true {
            guard let other = branch(hit), nodes[other].parent == window, !active.contains(other) else { return nil }
        }
        return target
    }

    private static func sameButton(_ left: AXNode, _ right: AXNode) -> Bool {
        guard left.role == right.role, left.enabled == right.enabled, left.label == right.label,
              left.identifier == right.identifier, NativeTextResponder.rect(left) == NativeTextResponder.rect(right),
              right.attributes["attributeSource"] as? String == "axp-native-snapshot",
              right.attributes["externalProcessReference"] as? Bool != true else { return false }
        return ["nativeElement", "nativeAttributes"].allSatisfy { key in
            guard let original = left.attributes[key] as? [String: Any],
                  let other = right.attributes[key] as? [String: Any] else { return false }
            return (try? jsonData(original) == jsonData(other)) == true
        }
    }

    func matches(_ reply: [String: Any], device: String, displayID: UInt64, uniqueID: String?,
                 screen: CGRect) -> Bool {
        guard reply["version"] as? Int == 1, reply["deviceID"] as? String == device,
            Self.generation(reply) == lease,
            let display = reply["display"] as? [String: Any], AXPSnapshot.rect(display) == screen,
            display["displayID"] as? UInt64 == displayID, display["displayUniqueID"] as? String == uniqueID,
            let hit = reply["tapHit"] as? [String: Any],
            hit["x"] as? Double == point.x, hit["y"] as? Double == point.y,
            hit["pid"] as? Int == pid, hit["objectID"] as? String == objectID,
            hit["application"] as? Bool == false, let live = hit["attributes"] as? [String: Any]
        else { return false }
        // Include raw geometry, traits, label, value and visibility. In particular,
        // a button can keep its identity while becoming disabled or selected.
        return (try? jsonData(attributes) == jsonData(live)) == true
    }

    private static func generation(_ facts: [String: Any]) -> String? {
        guard let connection = facts["connectionLease"] as? [String: Any],
            connection["state"] as? String == "current", let value = connection["generation"] as? String,
            UUID(uuidString: value) != nil else { return nil }
        return value
    }
}

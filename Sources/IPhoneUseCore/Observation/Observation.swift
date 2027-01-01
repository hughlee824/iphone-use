import Foundation
import CoreGraphics
import IPhoneUseRunnerSupport

struct AXNode {
    let index: Int
    let parent: Int?
    let role: String
    let attributes: [String: Any]

    var label: String { attributes["label"] as? String ?? "" }
    var identifier: String { attributes["identifier"] as? String ?? "" }
    // Missing source state is unknown, never an implicit permission to act.
    var enabled: Bool? { attributes["enabled"] as? Bool }
    var value: Any? {
        guard let value = attributes["value"], !(value is NSNull), (value as? String) != "" else {
            return nil
        }
        return value
    }
    var ref: String { "e\(index + 1)" }
}

// Only known reasons may appear in compact output or session diagnostics.
enum PartialAXReason: String {
    case visualReview = "visual_review"
    case visualPoint = "visual_point"
    case applicationOnly = "application_only"
    case missing = "candidate_result_missing"
    case duplicate = "candidate_identity_duplicate"

    init?(_ collection: [String: Any]) {
        guard let value = collection["reason"] as? String else { return nil }
        self.init(rawValue: value)
    }
}

// Device facts only. Backend-specific element types are translated by the adapter.
struct CapturedObservation {
    let nodes: [AXNode]
    let metadata: [String: Any]
    let screenshot: Data
    // Transient pixels of this immutable screenshot. Never stored in the observation cache.
    var validatedPixels: FrameFingerprint?
    var decodedInputImage: ScreenImage?
    var forStorage: Self {
        var stored = self
        stored.validatedPixels = nil
        stored.decodedInputImage = nil
        return stored
    }

    var partialAXReason: PartialAXReason? {
        guard metadata["axStatus"] as? String == "partial",
            let collection = metadata["axCollection"] as? [String: Any] else { return nil }
        return PartialAXReason(collection)
    }

    var hasDeduplicatedCandidates: Bool {
        guard partialAXReason == .duplicate, let collection = metadata["axCollection"] as? [String: Any]
        else { return false }
        return collection["visibilityCoverage"] as? String == "deduplicated_candidates"
    }

    func fingerprint() throws -> FrameFingerprint { try validatedPixels ?? FrameFingerprint(png: screenshot) }
    // Keep the full comparison in snapshot metadata. Both receipt formats use the same AX-point geometry.
    var stabilityReceipt: [String: Any]? {
        guard let stability = metadata["postActionStability"] as? [String: Any] else { return nil }
        let before = stability["beforeAX"] as? [String: Any]
        let change = stability["axFrameChange"] as? [String: Any]
        let fields = ["stable", "reason", "stableOutsideRegion", "dynamicRegionPoints"]
        var receipt = stability.filter { fields.contains($0.key) || $0.key == "automaticReplayAllowed" }
        receipt["beforeAX"] = before?.filter { fields.contains($0.key) }
        receipt["axFrameChange"] = change?.filter { ["status", "changedBoundsPoints"].contains($0.key) }
        if (metadata["previewTap"] as? [String: Any])?["fallback"] as? Bool == true {
            // Preview evidence failed. The actual stability result above belongs to the native fallback.
            receipt["previewFallback"] = true
        }
        return receipt
    }
    // Historical comparison input only; never a current screenshot or action target.
    var axComparisonScreenshot: Data?
}

struct ObservationReference {
    let observation: String
    let node: Int?

    init(_ value: String, observationOnly: Bool = false) throws {
        let format = observationOnly ? #"^o[1-9][0-9]*\z"# : #"^o[1-9][0-9]*(?::e[1-9][0-9]*)?$"#
        guard value.range(of: format, options: .regularExpression) != nil else {
            throw IPhoneUseError("invalid_reference", observationOnly
                ? "Use the current observation oN. Send a separate tap to change focus."
                : "Use an observation or element reference, such as o1 or o1:e2")
        }
        let parts = value.split(separator: ":")
        observation = String(parts[0])
        if parts.count == 2 {
            guard let number = Int(parts[1].dropFirst()) else {
                throw IPhoneUseError("invalid_reference", "Element number is too large")
            }
            node = number - 1
        } else {
            node = nil
        }
    }
}

// Accessed only on the host's serial work queue. No device calls are made by inspect.
final class ObservationCache {
    struct Entry {
        let id: String
        let capture: CapturedObservation
        let directory: URL
        var validity: String
        let storedAtUptime: TimeInterval
        var taskFrame: TaskFrame?
        var passages: [String] = []

        // A review image is current evidence for diagnostics and HID
        // recovery. Only the later controls observation has an input ID.
        var inputID: String? { capture.metadata["reviewLease"] == nil ? id : nil }
    }
    let directory: URL
    var ownedDirectory: stat?
    var entries: [Entry] = []
    var textOutputs: [String: [CachedAXText]] = [:]
    var nextTextOutputID = 1
    private var nextID = 1
    private(set) var currentID: String?
    var taskCheckpoint: TaskCheckpoint?

    init(directory: URL) { self.directory = directory.appendingPathComponent("observations") }

    func invalidate(_ reason: String) {
        taskCheckpoint = nil
        if let index = entries.firstIndex(where: { $0.id == currentID }) { entries[index].validity = reason }
        currentID = nil
    }

    func beginAction() -> String? {
        let previous = currentID
        invalidate("action_pending")
        return previous
    }

    func finishAction(previous: String?, dispatched: Bool) {
        guard let index = entries.firstIndex(where: { $0.id == previous }) else { return }
        entries[index].validity = dispatched ? "invalidated" : "current"
        if !dispatched { currentID = previous }
    }

    private func verifyOwnership() throws {
        guard let ownedDirectory else { return }
        var current = stat()
        guard lstat(directory.path, &current) == 0, current.st_dev == ownedDirectory.st_dev,
            current.st_ino == ownedDirectory.st_ino else { throw SessionCacheGuard.invalid }
    }

    func store(_ capture: CapturedObservation) throws -> [String: Any] {
        try verifyOwnership()
        let id = "o\(nextID)"
        nextID += 1
        let location = directory.appendingPathComponent(id)
        try SessionPaths.secureDirectory(directory)
        try SessionPaths.secureDirectory(location)
        do {
            try capture.screenshot.write(to: location.appendingPathComponent("screen.png"), options: .atomic)
            var metadata = capture.metadata
            if let reference = capture.axComparisonScreenshot {
                do {
                    let path = location.appendingPathComponent("ax-before.png")
                    try reference.write(to: path, options: .atomic)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
                } catch {
                    try? FileManager.default.removeItem(at: location.appendingPathComponent("ax-before.png"))
                    metadata["axComparisonEvidenceError"] = "Could not retain AX comparison screenshot"
                }
            }
            let nodes = capture.nodes.map { node -> [String: Any] in
                var attributes = node.attributes
                attributes["ref"] = "\(id):\(node.ref)"
                attributes["role"] = node.role
                return attributes
            }
            let snapshot = try observationSnapshotData(
                ["observation": id, "metadata": metadata, "nodes": nodes], metadata: metadata)
            try snapshot.write(to: location.appendingPathComponent("snapshot.json"), options: .atomic)
            for file in ["screen.png", "snapshot.json"] {
                try FileManager.default.setAttributes(
                    [.posixPermissions: 0o600], ofItemAtPath: location.appendingPathComponent(file).path)
            }
        } catch {
            try? FileManager.default.removeItem(at: location)
            throw error
        }
        invalidate("superseded")
        entries.append(
            Entry(
                id: id, capture: capture.forStorage, directory: location,
                validity: capture.metadata["reviewLease"] == nil ? "current" : "evidence",
                storedAtUptime: ProcessInfo.processInfo.systemUptime))
        currentID = id
        if entries.count > 2 {
            try FileManager.default.removeItem(at: entries[0].directory)
            textOutputs.removeValue(forKey: entries[0].id)
            entries.removeFirst()
        }
        return result(entries.last!, detail: nil)
    }

    func inspect(_ reference: ObservationReference, offset: Int, query: String? = nil) throws -> [String: Any] {
        if let query {
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, query.utf8.count <= 256,
                query.rangeOfCharacter(from: .controlCharacters) == nil
            else {
                throw IPhoneUseError(
                    "invalid_inspect_query",
                    "Query must be 1–256 UTF-8 bytes without control characters or blank-only text")
            }
        }
        guard let entry = entries.first(where: { $0.id == reference.observation }) else {
            throw IPhoneUseError(
                "observation_unavailable", "Snapshot is no longer cached; observe again for new data")
        }
        if let node = reference.node, !entry.capture.nodes.indices.contains(node) {
            throw IPhoneUseError(
                "node_not_captured", "This node was not captured; inspect cannot fetch missing source data")
        }
        var indices = subtree(entry.capture.nodes, root: reference.node)
        if let query {
            indices = indices.filter { index in
                let node = entry.capture.nodes[index]
                let value = node.value.map { ($0 as? String) ?? quoted($0) } ?? ""
                return [node.label, node.identifier, value, node.role].contains {
                    $0.range(of: query, options: .caseInsensitive) != nil
                }
            }
        }
        guard offset >= 0, offset < indices.count || (offset == 0 && indices.isEmpty) else {
            throw IPhoneUseError(
                "invalid_offset",
                "Offset must address a \(query == nil ? "node" : "match") in this cached subtree")
        }
        return result(
            entry, detail: Detail(reference: reference, indices: indices, offset: offset, query: query))
    }

    // A current reference is only a candidate: the backend must validate it on the live device.
    func resolveCurrent(_ reference: ObservationReference) throws -> AXNode {
        guard let entry = entries.first(where: { $0.id == reference.observation }), currentID == entry.id
        else {
            throw IPhoneUseError("stale_reference", "Observe again before using this reference for an action")
        }
        guard let index = reference.node, entry.capture.nodes.indices.contains(index) else {
            throw IPhoneUseError("node_not_captured", "An element captured in this observation is required")
        }
        return entry.capture.nodes[index]
    }

    func resolveTextConfirmation(_ reference: ObservationReference, nativeOnly: Bool = true) throws
        -> [String: Any] {
        guard reference.node == nil,
            let entry = entries.first(where: { $0.id == reference.observation }), currentID == entry.id,
            !nativeOnly || entry.capture.metadata["backend"] as? String == "apple-native"
        else {
            throw IPhoneUseError(
                "stale_reference", "Use the current screenshot oN after visually checking the text result")
        }
        var metadata = entry.capture.metadata
        metadata["hostStoredAtUptime"] = entry.storedAtUptime
        return metadata
    }

    func clear() throws {
        invalidate("session_closed")
        entries.removeAll()
        textOutputs.removeAll()
        if FileManager.default.fileExists(atPath: directory.path) {
            try verifyOwnership()
            try FileManager.default.removeItem(at: directory)
        }
    }
}

func quoted(_ value: Any) -> String {
    guard
        let data = try? JSONSerialization.data(
            withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
    else { return "null" }
    return String(data: data, encoding: .utf8)!
}

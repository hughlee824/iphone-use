import CryptoKit
import Foundation
import IPhoneUseRunnerSupport

extension AXNode.NativeObject {
    var taskIdentity: String { quoted([String(pid), objectID]) }
}

struct TaskElement: Codable {
    let ref: String
    let role: String
    let label: String
    let rect: ScreenRect
    var identifier = ""
    var value: String?
    var valueTruncated: Bool?
    var focused = false
    var state: String?
    var disabled = false
    var parent: String?
    var identity: String?
    var searchCaption: TaskSearchCaption?
    var canReadIdentifier: Bool?
    var disclosure: ScreenRect?
    var clippedSection: String?

    var box: CGRect { rect.cgRect }
    // Preserve the preview for reading. Only a complete value can describe an edit.
    var completeValue: String? { valueTruncated == true ? nil : value }
    var isEditor: Bool { ["search_field", "text_field", "text_view"].contains(role) }
    var center: CGPoint { CGPoint(x: box.midX, y: box.midY) }

    func hasExactValue(_ text: String) -> Bool {
        completeValue?.utf8.elementsEqual(text.utf8) == true
    }
}

/// Private, short-lived projection. Only an in-memory observation under the device
/// queue can supply targets. PNG files used for reading must match that same entry.
struct TaskFrame: Codable {
    let observation: String
    let screen: ScreenRect
    let display: String
    let bundle: String?
    let digest: Data
    let elements: [TaskElement]
    // Optional text from the same compact document. Never included in elements or hit testing.
    var axPassages: [String]?
    var textRows: [TaskTextRow]?
    var navigationTitles: [String]?
    var searchHint: TaskSearchAccessory?
    var searchEcho: TaskSearchAccessory?
    var visualLease: String?
    var preview: String?
    var geometry: String?
    var previewOwner: String?
    var readingSurface: TaskReadingSurface?
    var galleryPane: ScreenRect?
    var axLease: String?
    var readingQuiet = false
    var deferredSearchEditor = false
    var inputKeyboard: SystemKeyboard?
    var keyboard = false
    var interrupted = false
    var applicationSheet: Bool?
    var stable = true
    var partial = false
    var pendingRowKeys: [Data]?
    var singlePageList: Bool?
    var missingTree: MissingTree?
    var reportedForeground: String?
    // A normal, full-screen observation can lack an AX owner. A borrowed
    // reading/review image or conflicting application metadata cannot.
    var screenOnly: Bool?
    var homeSource: Bool?
    var launcherVisible: Bool?
    var sampledUptime: Double?
    var visualReview: Bool?

    var bounds: CGRect { screen.cgRect }
    var visual: Bool { visualLease != nil }
    var hasKeys: Bool { keyboard || elements.contains { $0.role == "key" } }

    static func project(_ capture: CapturedObservation, id: String) throws -> Self {
        let meta = capture.metadata
        guard meta["backend"] as? String == "apple-native",
              let raw = meta["screenContext"] as? [String: Any],
              let context = try? JSONDecoder().decode(ScreenContext.self, from: jsonData(raw)),
              context.valid, context.scope == context.screen,
              let display = meta["displayID"] as? UInt64,
              let rotation = meta["displayRotation"] as? String,
              let session = meta["sessionGeneration"] as? String else {
            throw IPhoneUseError("task_context_unavailable", "Need a current Standard device screen")
        }
        let identity = quoted([session, String(display), meta["displayUniqueID"] as? String ?? "",
                               rotation, String(context.orientation)])
        let selected = Set(capture.nodes.compactMap { $0.attributes["visible"] as? Bool == true ? $0.index : nil })
        let layout = AXListContext(capture.nodes, selected: selected, screen: context.screen.cgRect)
        let rows = Self.visible(capture.nodes, indices: selected, layout: layout, on: context.screen.cgRect)
        var result = Self(observation: id, screen: context.screen, display: identity, bundle: application(meta),
                          digest: Data(SHA256.hash(data: capture.screenshot)), elements: rows)
        result.recordLookupHints(capture.nodes)
        let cleanup = meta["axCleanup"] as? TaskReply
        result.axLease = (cleanup?["connectionLease"] as? TaskReply)?["generation"] as? String
        let hint = TaskSearchAccessory.project(capture.nodes, screen: context.screen.cgRect, includeToolbar: true)
        if hint?.toolbar == .readback { result.searchEcho = hint } else { result.searchHint = hint }
        result.deferredSearchEditor = capture.partialAXReason == .applicationOnly || capture.nodes.contains {
            guard $0.role == "search_field", $0.attributes["visible"] == nil,
                  $0.attributes["hidden"] as? Bool != true, let box = NativeTextResponder.rect($0) else { return false }
            return context.screen.cgRect.contains(box)
        }
        result.recordVisualSource(meta)
        if capture.nodes.contains(where: { $0.role == "image" }),
           let pane = NativeGallerySurface.pane(capture, bounds: context.screen.cgRect) {
            result.galleryPane = ScreenRect(pane)
        }
        if result.visual, result.visualReview != true {
            result.readingQuiet = meta["readingQuiet"] as? Bool == true
            guard meta["captureSource"] as? String == "preview_decoded_frame",
                  (meta["previewGuardLease"] as? String)?.isEmpty == false, result.preview?.isEmpty == false,
                  result.geometry?.isEmpty == false, rows.isEmpty, context.keyboardCount == 0 else {
                throw IPhoneUseError("task_frame_missing", "The reading frame is no longer bound to this display")
            }
        }
        result.inputKeyboard = SystemKeyboard.project(capture.nodes, screen: context.screen.cgRect,
                                                    png: capture.screenshot)
        result.keyboard = context.keyboardCount > 0
        if result.bundle == "com.apple.springboard" {
            result.homeSource = meta["sourceBundleId"] as? String == result.bundle
        }
        result.launcherVisible = meta["visualHomeScreen"] as? Bool
        result.recordCaptureState(capture)
        result.recordText(capture.nodes, layout: layout)
        return result
    }

    private mutating func recordText(_ nodes: [AXNode], layout: AXListContext) {
        guard !visual, !interrupted, bundle != nil,
              let text = TaskTextRow.project(nodes, layout: layout) else { return }
        textRows = text.rows.isEmpty ? nil : text.rows
        navigationTitles = Self.titles(text.titles, layout: layout, frame: self)
    }

    private mutating func recordVisualSource(_ meta: TaskReply) {
        if let lease = meta["reviewLease"] as? String {
            visualLease = lease
            visualReview = true
        } else {
            visualLease = meta["readingLease"] as? String
        }
        preview = meta["previewGeneration"] as? String
        geometry = meta["previewObservationGeometry"] as? String
        previewOwner = meta["previewGuardLease"] as? String
        readingSurface = TaskReadingSurface(metadata: meta)
    }

    private mutating func recordCaptureState(_ capture: CapturedObservation) {
        if capture.partialAXReason == .visualReview { visualReview = true }
        let meta = capture.metadata
        let overlays = capture.nodes.filter {
            ["alert", "sheet", "dialog", "action_sheet"].contains($0.role)
                && $0.attributes["visible"] as? Bool != false && $0.attributes["hidden"] as? Bool != true
        }
        interrupted = !overlays.isEmpty
        if interrupted, bundle != nil, Self.ownedSheet(overlays, root: capture.nodes.first) {
            applicationSheet = true
        }
        stable = capture.stabilityReceipt?["stable"] as? Bool != false
        partial = meta["sourceTruncated"] as? Bool != false || meta["axStatus"] as? String != "available"
        if let time = meta["captureStartedUptime"] as? Double, time.isFinite, time > 0,
           time <= ProcessInfo.processInfo.systemUptime {
            sampledUptime = time
        }
        if !visual, capture.nodes.isEmpty {
            missingTree = MissingTree(metadata: meta)
            reportedForeground = meta["foregroundBundleId"] as? String
            if capture.unownedScreen { screenOnly = true }
        }
    }

    func hasScreen(for expected: String? = nil) -> Bool {
        screenOnly == true && !visual && !interrupted && bundle == nil && elements.isEmpty
            && (reportedForeground == nil || expected == nil || reportedForeground == expected)
    }

    /// A picker presented by the current app can be a normal destination.
    /// Alerts, action sheets, foreign processes and unknown owners stay
    /// outside this classification.
    static func ownedSheet(_ overlays: [AXNode], root: AXNode?) -> Bool {
        guard !overlays.isEmpty, let root, root.role == "application",
              let owner = root.confirmedLocalProcessID else { return false }
        return overlays.allSatisfy { $0.role == "sheet" && $0.confirmedLocalProcessID == owner }
    }

    private static func application(_ meta: [String: Any]) -> String? {
        guard meta["axScope"] as? String == "application",
              let bundle = meta["axApplicationBundleId"] as? String, !bundle.isEmpty,
              (meta["sourceBundleId"] as? String ?? bundle) == bundle,
              (meta["foregroundBundleId"] as? String ?? bundle) == bundle else { return nil }
        return bundle
    }

    private static func visible(_ nodes: [AXNode], indices: Set<Int>, layout: AXListContext,
                                on screen: CGRect) -> [TaskElement] {
        let captions = TaskSearchCaption.project(nodes)
        let markers = TaskDisclosure.markers(nodes)
        return nodes.compactMap { node in
            guard indices.contains(node.index), !layout.hidden[node.index],
                  !layout.unlocatedRow[node.index], let box = NativeTextResponder.rect(node),
                  !box.isEmpty, layout.bounds[node.index].contains(
                    CGRect(x: box.midX - 1, y: box.midY - 1, width: 2, height: 2)) else {
                return nil
            }
            let state = node.attributes["textState"] as? String
            let text = state == "empty" ? "" : node.value.map { String(describing: $0) }
            let preview = text?.prefix(512)
            let readable = !node.identifier.isEmpty && node.identifier.count <= 128
                && node.attributes["externalProcessReference"] as? Bool == false
                && node.attributes["candidateVisibilityUnknown"] as? Bool != true
                && node.attributes["hidden"] as? Bool != true
            return TaskElement(ref: node.ref, role: node.role, label: String(node.label.prefix(768)),
                               rect: ScreenRect(box), identifier: String(node.identifier.prefix(200)),
                               value: preview.map(String.init),
                               valueTruncated: preview?.endIndex == text?.endIndex ? nil : true,
                               focused: node.attributes["keyboardFocus"] as? Bool == true, state: state,
                               disabled: node.enabled == false, parent: node.parent.map { "e\($0 + 1)" },
                               identity: node.nativeObject?.taskIdentity, searchCaption: captions[node.index],
                               canReadIdentifier: readable ? true : nil, disclosure: markers[node.index],
                               clippedSection: markers[node.index].flatMap { _ in
                                   TaskDisclosure.clippedSection(for: node, in: nodes, screen: screen)
                               })
        }
    }

    func checkedImage(_ data: Data) throws -> Data {
        guard !data.isEmpty, data.count <= 24 << 20, Data(SHA256.hash(data: data)) == digest else {
            throw IPhoneUseError("task_image_expired", "The screenshot no longer belongs to this observation")
        }
        return data
    }
}

extension HostRequestExecution {
    func attachTaskFrame() {
        guard request["includeTaskFrame"] as? Bool == true, config.backend == "apple-native",
              operation != "batch-inspect", let entry = observations.entries.last,
              let facts = response["result"] as? [String: Any], observations.currentID == entry.id,
              facts[operation == "observe" ? "observation" : "afterObservationID"] as? String == entry.id else {
            return
        }
        response["taskFrame"] = try? taskFrame(entry)
    }

    func taskFrame(_ entry: ObservationCache.Entry) throws -> [String: Any] {
        try jsonObject(observations.projection(of: entry).encoded())
    }
}

extension ObservationCache {
    /// Host-only projection of an immutable capture. The action resolver and
    /// the task interpreter use the very same keyboard and toolbar reading.
    func projection(of entry: Entry) throws -> TaskFrame {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else {
            throw TaskExecution.noFrame
        }
        if let frame = entries[index].taskFrame { return frame }
        var frame = try TaskFrame.project(entries[index].capture, id: entry.id)
        if !entries[index].passages.isEmpty, !frame.visual {
            frame.axPassages = entries[index].passages
        }
        entries[index].taskFrame = frame
        return frame
    }
}

extension TaskFrame {
    func encoded(limit: Int = 512 * 1024) throws -> Data {
        // Optional reading text and lookup hints must never displace a usable task frame.
        let encoder = JSONEncoder()
        var data = try encoder.encode(self)
        var visible = self
        if data.count > limit, textRows != nil || navigationTitles != nil {
            visible.textRows = nil
            visible.navigationTitles = nil
            data = try encoder.encode(visible)
        }
        if data.count > limit, axPassages != nil {
            visible.axPassages = nil
            data = try encoder.encode(visible)
        }
        if data.count > limit, pendingRowKeys != nil || singlePageList != nil {
            visible.pendingRowKeys = nil
            visible.singlePageList = nil
            data = try encoder.encode(visible)
        }
        guard data.count <= limit else {
            throw IPhoneUseError("task_frame_too_large", "Inspect the current observation in smaller sections")
        }
        return data
    }
}

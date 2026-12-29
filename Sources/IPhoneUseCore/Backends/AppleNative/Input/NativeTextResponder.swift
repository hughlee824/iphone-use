import Foundation
import IPhoneUseRunnerSupport

// A responder token is meaningful only within the same AX reader lease and foreground application.
struct NativeTextResponder: Equatable {
    let lease: String
    let bundle: String
    let pid: Int
    let objectID: String
    let role: String
    let identifier: String
    let field: ScreenRect
    let insertAlias: InsertAlias?

    init?(_ capture: CapturedObservation, selecting selected: AXNode? = nil, preparingKeyboard: Bool = false) {
        let metadata = capture.metadata
        guard metadata["axStatus"] as? String == "available", metadata["sourceTruncated"] as? Bool != true,
            let cleanup = metadata["axCleanup"] as? [String: Any],
            let bundle = metadata["axApplicationBundleId"] as? String else { return nil }
        // The software keyboard can mark the focused editor as covered. Bind
        // only its identity here. The existing live read after registration
        // still requires that same editor to be visible before sending a key.
        if preparingKeyboard, selected == nil, let node = AXNode.keyboardFocus(in: capture.nodes),
           node.attributes["visible"] as? Bool == false, node.attributes["hidden"] as? Bool != true,
           let pid = node.confirmedLocalProcessID, !SystemKeyboard.keyLabels(capture.nodes, owner: pid).isEmpty {
            self.init(node: node, cleanup: cleanup, bundle: bundle, insertAlias: nil, coveredByKeyboard: true)
        } else {
            self.init(nodes: capture.nodes, cleanup: cleanup, bundle: bundle, selecting: selected)
        }
    }

    private init?(nodes: [AXNode], cleanup: [String: Any], bundle: String, selecting selected: AXNode?) {
        let matches: [AXNode]
        if let selected, selected.attributes["attributeSource"] as? String == "axp-native-snapshot",
            let token = selected.attributes["nativeElement"] as? [String: Any],
            let pid = token["pid"] as? Int, let identity = token["objectID"] as? String {
            matches = nodes.filter {
                let element = $0.attributes["nativeElement"] as? [String: Any]
                return element?["pid"] as? Int == pid && element?["objectID"] as? String == identity
            }
        } else if selected == nil {
            matches = nodes.filter { $0.attributes["keyboardFocus"] as? Bool == true }
        } else { return nil }
        guard matches.count == 1, let node = matches.first else { return nil }
        self.init(node: node, cleanup: cleanup, bundle: bundle, insertAlias: nil)
    }

    init?(node: AXNode, cleanup: [String: Any], bundle: String, insertAlias: InsertAlias?,
          coveredByKeyboard: Bool = false) {
        guard !bundle.isEmpty, let connection = cleanup["connectionLease"] as? [String: Any],
            let lease = connection["generation"] as? String, UUID(uuidString: lease) != nil,
            ["text_field", "search_field", "text_view"].contains(node.role),
            node.attributes["externalProcessReference"] as? Bool != true, node.enabled != false,
            coveredByKeyboard || node.attributes["visible"] as? Bool != false,
            let element = node.attributes["nativeElement"] as? [String: Any],
            let pid = element["pid"] as? Int, pid > 0, let objectID = element["objectID"] as? String,
            let number = UInt64(objectID), number > 0, let field = Self.rect(node) else { return nil }
        self.lease = lease; self.bundle = bundle; self.pid = pid
        self.objectID = objectID; role = node.role; identifier = node.identifier; self.field = ScreenRect(field)
        self.insertAlias = insertAlias
    }

    func matchesFocus(_ snapshot: AXPSnapshot, source: [String: Any], screen: CGRect) -> Bool {
        focusedNode(snapshot, source: source, screen: screen) != nil
    }

    // Resolve the current node once. Duplicate paths can move or coalesce between AX reads.
    func focusedNode(_ snapshot: AXPSnapshot, source: [String: Any], screen: CGRect) -> AXNode? {
        // Live preflight decodes AX directly, without the capture's axStatus/sourceTruncated checks.
        guard source["displayRotation"] as? String == "rot0", source["nativeRotation"] as? String == "rot0",
            snapshot.screen == screen, snapshot.displayID == source["displayID"] as? UInt64,
            snapshot.displayUniqueID == nil || snapshot.displayUniqueID == source["displayUniqueID"] as? String,
            (snapshot.collection["omittedSupplementalCandidateCount"] as? Int ?? 0) == 0 else { return nil }
        if let insertAlias {
            let current = Self.focusedInsert(nodes: snapshot.nodes, collection: snapshot.collection,
                screen: screen, cleanup: snapshot.cleanup, bundle: snapshot.bundle)
            guard let live = current?.insertAlias, live.window == insertAlias.window,
                  sameEditor(as: current) else { return nil }
            return snapshot.nodes[live.index]
        }
        guard !snapshot.hasPartialCandidates, let node = AXNode.keyboardFocus(in: snapshot.nodes),
              let current = Self(node: node, cleanup: snapshot.cleanup, bundle: snapshot.bundle, insertAlias: nil),
              current.visibleField(on: ScreenRect(screen)) != nil, sameEditor(as: current) else { return nil }
        return node
    }

    func sameEditor(as other: Self?) -> Bool {
        guard let other else { return false }
        return lease == other.lease && bundle == other.bundle && pid == other.pid
            && objectID == other.objectID && role == other.role && identifier == other.identifier
    }

    var focusPoint: CGPoint { CGPoint(x: field.cgRect.midX, y: field.cgRect.midY) }

    // Only the tap to focus a specific AX editor has this scope. Keep the original
    // geometry and hit checks even when the field's pixels have not changed.
    func focusTapCheck(
        in frame: CapturedObservation, selecting selected: AXNode, guard baseline: ScreenGuard, context: ScreenContext,
        switchingFrom source: NativeEditorContext?, allowLocalSearch: Bool = false
    ) throws -> ScreenGuard.Check? {
        guard self == NativeTextResponder(frame, selecting: selected),
            let collection = frame.metadata["axCollection"] as? [String: Any],
            let hit = collection["focusHit"] as? [String: Any],
            hit["pid"] as? Int == pid, hit["objectID"] as? String == objectID,
            hit["x"] as? Double == focusPoint.x, hit["y"] as? Double == focusPoint.y,
            baseline.regions.map(\.rect) == [field] else { return nil }
        var check = try baseline.check(png: frame.screenshot, context: context)
        // A live AX hit already proves which search editor would receive the tap.
        // A changing banner outside a pixel-identical field is not an input target.
        let sameSearch = allowLocalSearch && source == nil && role == "search_field"
            && selected.role == role && check.regionChanges == [0] && context.keyboardCount == 0
            && !frame.nodes.contains { $0.attributes["keyboardFocus"] as? Bool == true }
        check.diagnosticOnlyGlobal = source?.sourceStillFocused(in: frame) == true || sameSearch
        return check
    }

    func visibleField(on screen: ScreenRect) -> ScreenRect? {
        guard field.valid, screen.valid else { return nil }
        let clipped = ScreenRect(field.cgRect.intersection(screen.cgRect))
        return clipped.valid ? clipped : nil
    }

    func hasVisibleFocus(in capture: CapturedObservation, on screen: ScreenRect) -> Bool {
        guard let current = NativeTextResponder(capture), current.visibleField(on: screen) != nil else { return false }
        return sameEditor(as: current)
    }

    static func rect(_ node: AXNode) -> CGRect? {
        (node.attributes["frame"] as? [String: Any]).flatMap(AXPSnapshot.rect)
    }
}

import Foundation
import IPhoneUseRunnerSupport

extension DeviceAction {
    // Only plain, observation-level insertion follows the existing keyboard responder.
    var insertsAtFocus: Bool {
        kind == "type" && !touchPaste && fields["mode"] as? String == "insert"
            && reference.node == nil && textRegion == nil && toolbarSearchText == nil
    }
}

// A responder token is meaningful only within the same AX reader lease and foreground application.
struct NativeTextResponder: Equatable {
    enum Use { case target, keyboardSetup, focusedEditor }

    let lease: String
    let bundle: String
    let pid: Int
    let objectID: String
    let role: String
    let identifier: String
    let field: ScreenRect
    let insertAlias: InsertAlias?

    init?(_ capture: CapturedObservation, selecting selected: AXNode? = nil, use: Use = .target) {
        let metadata = capture.metadata
        guard metadata["axStatus"] as? String == "available", metadata["sourceTruncated"] as? Bool != true,
            let cleanup = metadata["axCleanup"] as? [String: Any],
            let bundle = metadata["axApplicationBundleId"] as? String else { return nil }
        if let selected {
            guard let node = Self.selectedNode(selected, in: capture.nodes) else { return nil }
            self.init(node: node, cleanup: cleanup, bundle: bundle, insertAlias: nil)
            return
        }
        // AX can keep reporting a covered editor after its edit menu or keyboard disappears.
        // Focus identifies the keyboard recipient. It does not establish a touch target.
        guard let node = AXNode.keyboardFocus(in: capture.nodes) else { return nil }
        let keyboardCover = use == .keyboardSetup && node.attributes["visible"] as? Bool == false
            && node.confirmedLocalProcessID.map { !SystemKeyboard.keyLabels(capture.nodes, owner: $0).isEmpty } == true
        self.init(node: node, cleanup: cleanup, bundle: bundle, insertAlias: nil,
                  allowCoveredFocus: use == .focusedEditor || keyboardCover)
    }

    private static func selectedNode(_ selected: AXNode, in nodes: [AXNode]) -> AXNode? {
        guard selected.attributes["attributeSource"] as? String == "axp-native-snapshot",
            let token = selected.attributes["nativeElement"] as? [String: Any],
            let pid = token["pid"] as? Int, let identity = token["objectID"] as? String else { return nil }
        let matches = nodes.filter {
            let element = $0.attributes["nativeElement"] as? [String: Any]
            return element?["pid"] as? Int == pid && element?["objectID"] as? String == identity
        }
        return matches.count == 1 ? matches.first : nil
    }

    init?(node: AXNode, cleanup: [String: Any], bundle: String, insertAlias: InsertAlias?,
          allowCoveredFocus: Bool = false) {
        let coveredFocus = allowCoveredFocus && node.confirmedLocalProcessID != nil
            && node.attributes["keyboardFocus"] as? Bool == true && node.attributes["hidden"] as? Bool != true
            && node.attributes["structurallyHidden"] as? Bool != true
        guard !bundle.isEmpty, let connection = cleanup["connectionLease"] as? [String: Any],
            let lease = connection["generation"] as? String, UUID(uuidString: lease) != nil,
            ["text_field", "search_field", "text_view"].contains(node.role),
            node.attributes["externalProcessReference"] as? Bool != true, node.enabled != false,
            coveredFocus || node.attributes["visible"] as? Bool != false,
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
    func focusedNode(_ snapshot: AXPSnapshot, source: [String: Any], screen: CGRect,
                     inserting: Bool = false) -> AXNode? {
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
              let current = Self(node: node, cleanup: snapshot.cleanup, bundle: snapshot.bundle,
                                 insertAlias: nil, allowCoveredFocus: inserting),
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

import Foundation
import IPhoneUseRunnerSupport

// A responder token is meaningful only within the same AX reader lease and foreground application.
struct NativeTextResponder: Equatable {
    enum Use { case visibleEditor, focusedEditor }

    let lease: String
    let bundle: String
    let pid: Int
    let objectID: String
    let role: String
    let identifier: String
    let field: ScreenRect
    let insertAlias: InsertAlias?

    init?(_ capture: CapturedObservation, use: Use = .visibleEditor) {
        let metadata = capture.metadata
        guard metadata["axStatus"] as? String == "available", metadata["sourceTruncated"] as? Bool != true,
            let cleanup = metadata["axCleanup"] as? [String: Any],
            let bundle = metadata["axApplicationBundleId"] as? String else { return nil }
        // AX can keep reporting a covered editor after its edit menu or keyboard disappears.
        // Focus identifies the keyboard recipient. It does not establish a touch target.
        guard let node = AXNode.keyboardFocus(in: capture.nodes) else { return nil }
        self.init(node: node, cleanup: cleanup, bundle: bundle, insertAlias: nil,
                  allowCoveredFocus: use == .focusedEditor)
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

    // A candidate read can renew its own lease. Resolve the responder from that
    // read only. This does not renew the public reference or any later action.
    func candidateNode(_ read: AXCandidateRead, source: [String: Any], screen: CGRect) -> AXNode? {
        // The IME can cover the editor after spelling begins. A candidate
        // belongs to the live keyboard for every edit mode.
        let snapshot = read.snapshot
        guard source["displayRotation"] as? String == "rot0", source["nativeRotation"] as? String == "rot0",
            snapshot.screen == screen, snapshot.displayID == source["displayID"] as? UInt64,
            snapshot.displayUniqueID == nil || snapshot.displayUniqueID == source["displayUniqueID"] as? String,
            (snapshot.collection["omittedSupplementalCandidateCount"] as? Int ?? 0) == 0 else { return nil }
        if let insertAlias {
            let current = Self.focusedInsert(nodes: snapshot.nodes, collection: snapshot.collection,
                screen: screen, cleanup: snapshot.cleanup, bundle: snapshot.bundle)
            guard let live = current?.insertAlias, live.window == insertAlias.window,
                  sameEditor(as: current, on: read.lease) else { return nil }
            return snapshot.nodes[live.index]
        }
        guard !snapshot.hasPartialCandidates, let node = AXNode.keyboardFocus(in: snapshot.nodes),
              let current = Self(node: node, cleanup: snapshot.cleanup, bundle: snapshot.bundle,
                                 insertAlias: nil, allowCoveredFocus: true),
              current.visibleField(on: ScreenRect(screen)) != nil,
              sameEditor(as: current, on: read.lease) else { return nil }
        return node
    }

    func sameEditor(as other: Self?) -> Bool {
        sameEditor(as: other, on: lease)
    }

    private func sameEditor(as other: Self?, on generation: String) -> Bool {
        guard let other else { return false }
        return generation == other.lease && bundle == other.bundle && pid == other.pid
            && objectID == other.objectID && role == other.role && identifier == other.identifier
    }

    func visibleField(on screen: ScreenRect) -> ScreenRect? {
        guard field.valid, screen.valid else { return nil }
        let clipped = ScreenRect(field.cgRect.intersection(screen.cgRect))
        return clipped.valid ? clipped : nil
    }

    static func rect(_ node: AXNode) -> CGRect? {
        (node.attributes["frame"] as? [String: Any]).flatMap(AXPSnapshot.rect)
    }
}

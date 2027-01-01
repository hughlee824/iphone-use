import XCTest
@testable import IPhoneUseCore

extension StandardCompactAXTests {
    private func identified(_ node: AXNode, _ object: Int, focused: Bool? = nil) -> AXNode {
        var attributes = node.attributes
        attributes["index"] = node.index
        attributes["parent"] = node.parent
        attributes["nativeElement"] = ["pid": 123, "objectID": String(object)] as [String: Any]
        attributes["keyboardFocus"] = focused
        return AXNode(index: node.index, parent: node.parent, role: node.role, attributes: attributes)
    }

    private func recovered(_ nodes: [AXNode]) -> CapturedObservation {
        var metadata = capture(nodes).metadata
        metadata["axStatus"] = "partial"
        metadata["sourceTruncated"] = true
        metadata["axCollection"] = [
            "strategy": "full_tree_candidate_visibility_keyboard_batch_v1",
            "reason": "candidate_identity_duplicate", "visibilityCoverage": "deduplicated_candidates"
        ]
        return CapturedObservation(nodes: nodes, metadata: metadata, screenshot: Data())
    }

    func testPartialAliasesPreserveDistinctControlsAndOriginalReferences() {
        let field = ("search_field", "UISearchTextField")
        let button = ("button", "UIButton")
        let nodes = [
            node(0, nil, ("group", "UIView"), "", (0, 100)),
            identified(node(1, 0, field, "Search", (20, 50), visible: true), 10),
            identified(node(2, 1, button, "Clear", (20, 25), visible: true), 11),
            node(3, nil, ("group", "UIView"), "", (0, 100)),
            identified(node(4, 3, field, "Search", (20, 50), visible: true), 10),
            identified(node(5, 4, button, "Clear", (20, 25), visible: true), 11),
            identified(node(6, 3, field, "Search", (20, 50), visible: true), 12),
            identified(node(7, 3, field, "Search", (20, 50), visible: true), 14),
            identified(node(8, nil, button, "Supplement", (100, 50), visible: true), 13)
        ]
        let source = recovered(nodes)
        let lines = StandardCompactAX.lines(source, id: "o1")
        XCTAssertEqual(lines.first, "obs=o1 ax=partial reason=candidate_identity_duplicate "
                       + "visibility=deduplicated_candidates refs=current_geometry truncated=true")
        XCTAssertEqual(Array(lines.dropFirst(2)), [
            "  [e2] search_field \"Search\" @0,20,100,50",
            "    [e3] button \"Clear\" @0,20,100,25",
            "  [e7] search_field \"Search\" @0,20,100,50",
            "  [e8] search_field \"Search\" @0,20,100,50",
            "  [e9] button \"Supplement\" @0,100,100,50"
        ])
        XCTAssertEqual(source.nodes.map(\.ref), (1...9).map { "e\($0)" })
        let full = StandardCompactAX.lines(capture(nodes), id: "o2")
        XCTAssertTrue(full.contains { $0.contains("[e5] search_field") })
        XCTAssertTrue(full.contains { $0.contains("[e6] button") })
    }

    func testConflictingBranchesAndDistinctOwnersStaySeparate() {
        let button = ("button", "UIButton")
        let source = recovered([
            identified(node(0, nil, button, "Item", (0, 30), visible: true), 1),
            identified(node(1, 0, button, "First", (0, 15), visible: true), 2),
            identified(node(2, nil, button, "Item", (0, 30), visible: true), 1),
            identified(node(3, 2, button, "Second", (0, 15), visible: true), 2),
            node(4, nil, ("group", "UIView"), "One", (0, 100)),
            identified(node(5, 4, button, "Open", (10, 10), visible: true), 3),
            node(6, nil, ("group", "UIView"), "Two", (0, 100)),
            identified(node(7, 6, button, "Open", (10, 10), visible: true), 3)
        ])
        let lines = StandardCompactAX.lines(source, id: "o1")
        XCTAssertEqual(lines.filter { $0.contains("\"Item\"") }.count, 2)
        XCTAssertTrue(lines.contains("    [e2] button \"First\" @0,0,100,15"))
        XCTAssertTrue(lines.contains("    [e4] button \"Second\" @0,0,100,15"))
        XCTAssertEqual(lines.filter { $0.contains("\"Open\"") }.count, 2)
    }

    func testPartialRepeatedUnqueriedOwnerFoldsOnlyItsOwnEquivalentLabels() {
        let button = ("button", "UIButton")
        let text = ("text", "UILabel")
        let source = recovered([
            identified(node(0, nil, button, "", (0, 60)), 1),
            identified(node(1, 0, text, "Title", (5, 20), visible: true), 3),
            identified(node(2, nil, button, "", (0, 60)), 1),
            identified(node(3, 2, text, "Title", (5, 20), visible: true), 3),
            identified(node(4, nil, button, "", (0, 60)), 2),
            identified(node(5, 4, text, "Title", (5, 20), visible: true), 3)
        ])
        XCTAssertEqual(Array(StandardCompactAX.lines(source, id: "o1").dropFirst(2)), [
            "  [e2] text \"Title\" @0,5,100,20",
            "  [e6] text \"Title\" @0,5,100,20"
        ])
    }

    func testPartialRowsClipBeforeFoldingAndDoNotExpandMissingEvidence() {
        let row = ("cell", "UITableViewCell")
        let button = ("button", "UIButton")
        let source = recovered([
            node(0, nil, ("table", "UITableView"), "", (0, 100)),
            node(1, 0, row, "Offscreen", (200, 50)),
            identified(node(2, 1, button, "Item", (0, 30), visible: true), 1),
            node(3, 0, row, "Top", (0, 10)),
            identified(node(4, 3, button, "Item", (0, 30), visible: true), 1),
            node(5, 0, row, "Bottom", (10, 20)),
            identified(node(6, 5, button, "Item", (0, 30), visible: true), 1),
            node(7, 5, ("text", "UILabel"), "Unqueried", (10, 10)),
            node(8, 0, row, "Hidden", (10, 20), visible: false),
            identified(node(9, 8, button, "Item", (0, 30), visible: true), 1)
        ])
        XCTAssertEqual(Array(StandardCompactAX.lines(source, id: "o1").dropFirst(2)), [
            "  [e5] button \"Item\" @0,0,100,30 clip=0,0,100,10",
            "  [e7] button \"Item\" @0,0,100,30 clip=0,10,100,20"
        ])
    }

    func testPartialUnknownFocusedFieldDoesNotMakeHiddenFieldOrKeyboardCharactersVisible() {
        let field = ("text_field", "UITextField")
        let key = ("key", "UIAccessibilityElementKBKey")
        let nodes = [
            identified(node(0, nil, field, "Name", (0, 25)), 1, focused: true),
            node(1, nil, ("group", "UIKeyboardLayoutStar"), "", (100, 100)),
            identified(node(2, 1, key, "q", (100, 20), visible: true), 2),
            identified(node(3, 1, key, "Return", (120, 20), visible: true), 3)
        ]
        let lines = StandardCompactAX.lines(recovered(nodes), id: "o1")
        XCTAssertTrue(lines[0].contains("[eN?]=AX visibility unknown"))
        XCTAssertEqual(Array(lines.dropFirst(2)), [
            "  [e1?] text_field \"Name\" keyboard_focus=true @0,0,100,25",
            "  [e4] key \"Return\" @0,120,100,20"
        ])
        let hidden = identified(node(0, nil, field, "Name", (0, 25), visible: false), 1, focused: true)
        XCTAssertEqual(StandardCompactAX.lines(recovered([hidden]), id: "o2").count, 2)
    }
}

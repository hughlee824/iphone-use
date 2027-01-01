import XCTest
@testable import IPhoneUseCore

final class TaskSearchCaptionTests: XCTestCase {
    private func row(_ index: Int, parent: Int?, role: String, title: String, area: (Int, Int),
                     flags: TaskReply = [:]) -> AXNode {
        var data: TaskReply = [
            "label": title, "externalProcessReference": false,
            "frame": ["x": area.0, "y": 150, "width": area.1, "height": 40],
            "nativeElement": ["pid": 91, "objectID": String(index + 1)] as TaskReply
        ]
        data.merge(flags) { _, new in new }
        return AXNode(index: index, parent: parent, role: role, attributes: data)
    }

    private func sample(glyph: String = "Search", titleFlags: TaskReply = [:]) -> [AXNode] {
        [row(0, parent: nil, role: "search_field", title: "Query", area: (20, 300),
             flags: ["keyboardFocus": true, "value": "Green Lane"]),
         row(1, parent: nil, role: "cell", title: "green lane", area: (0, 390), flags: ["visible": true]),
         row(2, parent: 1, role: "group", title: "", area: (0, 390)),
         row(3, parent: 2, role: "image", title: glyph, area: (17, 21)),
         row(4, parent: 2, role: "text", title: "green lane", area: (47, 115), flags: titleFlags)]
    }

    func testJoinedEditorAndOtherLabelsDoNotHideAnIdentifiedSearchAction() {
        var nodes = sample()
        nodes[0] = row(0, parent: nil, role: "search_field", title: "Query", area: (20, 300),
                       flags: ["keyboardFocus": true, "value": "GreenLane"])
        nodes.append(row(5, parent: nil, role: "cell", title: "greenlane", area: (0, 390), flags: ["visible": true]))
        XCTAssertNotNil(TaskSearchCaption.project(nodes)[1])
        nodes.append(row(6, parent: nil, role: "cell", title: "Green Lane", area: (0, 390), flags: ["visible": true]))
        XCTAssertNotNil(TaskSearchCaption.project(nodes)[1])
        XCTAssertNil(TaskSearchCaption.project(nodes)[6])
    }

    func testMultipleAliasesOfAnAutocompleteRowCannotBecomeAResult() throws {
        let host = try TaskHarness()
        var option = TaskHarness.row("Green Lane", 150, ref: "e2")
        option.searchCaption = try XCTUnwrap(TaskSearchCaption.project(sample())[1])
        var alias = TaskHarness.row("Green Lane", 150, ref: "e3")
        alias.searchCaption = option.searchCaption
        let page = TaskPage(host.frame(1, [editor("Green Lane"), option, alias]), result: [:])
        let step = try TaskStep(["op": "choose", "text": "Green Lane"])
        XCTAssertNil(try page.target(step, allowVision: false, resultsOnly: true))
    }

    func testSearchCaptionCannotAuthorizeAnUnrelatedOrHiddenAction() {
        XCTAssertTrue(TaskSearchCaption.project(sample(glyph: "Share")).isEmpty)
        for flag: TaskReply in [["externalProcessReference": true], ["hidden": true], ["visible": false],
                                ["candidateVisibilityUnknown": true], ["enabled": true]] {
            XCTAssertTrue(TaskSearchCaption.project(sample(titleFlags: flag)).isEmpty)
        }
        let button = row(5, parent: 2, role: "button", title: "Save", area: (55, 60))
        XCTAssertTrue(TaskSearchCaption.project(sample() + [button]).isEmpty)
    }

    private func editor(_ text: String, identity: String = "one") -> TaskElement {
        var item = TaskHarness.row("Search", 50, role: "search_field", value: text, focused: true)
        item.identity = identity
        return item
    }

    func testReadyQueryUsesReturnWithoutChasingSuggestions() throws {
        for suggestions in [false, true] {
            let host = try TaskHarness()
            let input = "Green Lane"
            var row = TaskHarness.row(input, 150, ref: "e2")
            row.searchCaption = TaskSearchCaption.project(sample())[1]
            let field = editor(input)
            let done = TaskHarness.row("All trails", 210, ref: "e3")
            host.replies = try [
                host.reply(host.frame(1, [editor("")])),
                host.reply(host.frame(2, suggestions ? [field, row] : [field]), source: "o1",
                           facts: ["keyboardReleaseQueued": true]),
                host.reply(host.frame(3, [done]), source: "o2", facts: ["keyboardReleaseQueued": true])
            ]
            let controller = try TaskController(entry: .local, fields: ["goal": "Find trails", "queries": [input]])
            let result = try host.continuous(controller)
            XCTAssertEqual(host.calls, ["batch-inspect", "type", "press"])
            XCTAssertEqual(result["ok"] as? Bool, true)
            XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
            XCTAssertEqual(host.fields.last?["key"] as? String, "return")
            XCTAssertEqual(host.fields.last?["taskSearchReturn"] as? Bool, true)
        }
    }

    func testQuickReaderDoesNotReplaceOtherWritingSystems() {
        XCTAssertTrue(TaskString.latin("Roadway 11, café"))
        XCTAssertFalse(TaskString.latin("Roadway 11，步道"))
        XCTAssertFalse(TaskString.latin("1120!"))
        XCTAssertFalse(TaskString.latin("公園"))
    }
}

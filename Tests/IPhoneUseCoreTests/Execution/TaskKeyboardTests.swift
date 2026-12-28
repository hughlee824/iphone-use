import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskKeyboardTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 390, height: 844)
    private let cell = CGRect(x: 70, y: 88, width: 112, height: 40)
    private func node(_ index: Int, role: String, type: String, frame: CGRect, parent: Int? = nil,
                      label: String = "", changes: TaskReply = [:]) -> AXNode {
        let values: TaskReply = [
            "attributeSource": "axp-native-snapshot", "label": label, "visible": true, "enabled": true,
            "externalProcessReference": false, "nativeElement": ["pid": 91, "objectID": String(index + 2)] as TaskReply,
            "frame": ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height],
            "nativeAttributes": ["5003": type]
        ]
        return AXNode(index: index, parent: parent, role: role, attributes: values.merging(changes) { $1 })
    }

    private func layout(type: String = "TUICandidateCell", attributes: TaskReply = [:]) -> [AXNode] {
        let field = node(0, role: "text_field", type: "UITextField",
                         frame: CGRect(x: 53, y: 53, width: 235, height: 30),
                         changes: ["keyboardFocus": true])
        let marker = node(1, role: "key", type: "UIAccessibilityElementKBKey",
                          frame: CGRect(x: 15, y: 895, width: 42, height: 45), label: "选 拼 音 ")
        let attrs = attributes.merging(["identifier": "水果"]) { old, _ in old }
        let candidate = node(2, role: "cell", type: type, frame: cell, changes: attrs)
        return [field, marker, candidate]
    }

    private func digit(_ number: String, parent: Int = 2, attributes: TaskReply = [:]) -> AXNode {
        node(3, role: "text", type: "UILabel", frame: CGRect(x: 74, y: 96, width: 18, height: 22),
             parent: parent, label: number, changes: attributes)
    }

    func testHardwareSearchActionBelongsToTheSystemKeyboardOfTheEditor() {
        func action(_ text: String, type: String = "UIAccessibilityElementKBKey",
                    changes: TaskReply = [:]) -> AXNode {
            node(4, role: "key", type: type, frame: CGRect(x: 295, y: 926, width: 90, height: 44),
                 label: text, changes: changes)
        }
        let editor = layout()[0]
        for label in ["搜索", "Search"] {
            let keyboard = TaskKeyboard.project([editor, action(label)], screen: screen)
            XCTAssertEqual(keyboard?.searchAction, true)
            XCTAssertEqual(keyboard?.choices, [])
        }
        for keys in [[action("Search", type: "AppButton")],
                     [action("Search", changes: ["nativeElement": ["pid": 453]])],
                     [action("Search", changes: ["hidden": true])],
                     [action("Search"), action("Send")], [action("Search"), action("换行")]] {
            XCTAssertNil(TaskKeyboard.project([editor] + keys, screen: screen)?.searchAction)
        }
    }

    func testCandidateUsesActualNativeShortcutAndNeverItsIndex() throws {
        let native = try XCTUnwrap(TaskKeyboard.project(layout() + [digit("6")], screen: screen))
        XCTAssertTrue(native.pinyin)
        XCTAssertEqual(native.choices, [.init(key: "6", word: "水果")])
        XCTAssertNil(TaskKeyboard.project([layout()[0], digit("3")], screen: screen))
        for rows in [layout(), layout(type: "OtherCell") + [digit("1")], layout() + [digit("1", parent: 0)],
                     layout(attributes: ["visible": false]) + [digit("2")],
                     layout() + [digit("1", attributes: ["externalProcessReference": true])],
                     layout() + [digit("1", attributes: ["hidden": true])], layout() + [digit("0")],
                     layout() + [digit("1"), digit("2")]] {
            XCTAssertEqual(TaskKeyboard.project(rows, screen: screen)?.choices, [])
        }
        let ambiguous = TaskKeyboard(pinyin: true, choices: [.init(key: "3", word: "海"), .init(key: "3", word: "湖")])
        XCTAssertNil(ambiguous.prefix(of: "海水"[...]))
    }

    func testMissingChildrenNeedOneVisibleSystemHighlightForSpace() throws {
        let nodes = layout(attributes: ["attributeSource": "axp-semantic-supplement"])
        let blue: [UInt8] = [60, 116, 251]
        let plain = try screenPNG()
        let highlighted = try screenPNG(patches: [(cell, blue)])
        let choice = TaskKeyboard.project(nodes, screen: screen, png: highlighted)
        XCTAssertEqual(choice?.choices, [.init(key: " ", word: "水果")])
        XCTAssertEqual(TaskKeyboard.project(nodes, screen: screen, png: plain)?.choices, [])
        XCTAssertEqual(TaskKeyboard.project(nodes + [nodes[2]], screen: screen, png: highlighted)?.choices, [])
        XCTAssertEqual(TaskKeyboard.project(nodes, screen: screen, png: Data([0]))?.choices, [])
        XCTAssertNil(TaskKeyboard.project(nodes + [nodes[0]], screen: screen, png: highlighted))
    }

    func testUnnumberedCandidatesAndExpanderBelongToTheCurrentKeyboard() {
        func arrow(_ type: String, _ changes: TaskReply = [:]) -> AXNode {
            node(3, role: "button", type: type, frame: CGRect(x: 302, y: 83, width: 42, height: 42),
                 label: "More", changes: changes)
        }
        let kind = "TUICandidateArrowButton"
        let strip = TaskKeyboard.project(layout() + [arrow(kind)], screen: screen)
        XCTAssertEqual(strip?.cells?.first?.word, "水果")
        XCTAssertEqual(strip?.cells?.first?.rect.cgRect, cell)
        XCTAssertEqual(strip?.expand?.cgRect.midX, 323)
        for item in [arrow("UIButton"), arrow(kind, ["hidden": true]),
                     arrow(kind, ["nativeElement": ["pid": 143]])] {
            XCTAssertNil(TaskKeyboard.project(layout() + [item], screen: screen)?.expand)
        }
        XCTAssertNil(TaskKeyboard.project(layout(type: "ListRow") + [arrow(kind)], screen: screen)?.cells)
    }

    func testSelectionIsPrivateAndCannotBecomeArbitraryTextOrReturn() throws {
        let valid: TaskReply = ["reference": "o3:e1", "includeTaskFrame": true, "text": "4", "expectedText": "he",
                                "taskSearchCandidate": "河", "textMethod": "keys", "mode": "insert",
                                "taskSearchEdit": true]
        XCTAssertNoThrow(try DeviceAction(operation: "type", request: valid, allowScreenText: true))
        XCTAssertThrowsError(try DeviceAction(operation: "type", request: valid))
        let changes: [TaskReply] = [["text": "0"], ["text": "44"], ["text": "a"], ["text": "\n"], ["text": ""],
                                    ["mode": "replace"], ["expectedText": ""], ["taskSearchEdit": false],
                                    ["textMethod": "paste"], ["reference": "o3"], ["includeTaskFrame": false]]
        for bad in changes {
            let request = valid.merging(bad) { $1 }
            XCTAssertThrowsError(try DeviceAction(operation: "type", request: request, allowScreenText: true))
        }
    }
}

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
            let keyboard = SystemKeyboard.project([editor, action(label)], screen: screen)
            XCTAssertEqual(keyboard?.searchAction, true)
            XCTAssertEqual(keyboard?.choices, [])
        }
        for keys in [[action("Search", type: "AppButton")],
                     [action("Search", changes: ["nativeElement": ["pid": 453]])],
                     [action("Search", changes: ["hidden": true])],
                     [action("Search"), action("Send")], [action("Search"), action("换行")]] {
            XCTAssertNil(SystemKeyboard.project([editor] + keys, screen: screen)?.searchAction)
        }
    }

    func testReturnUsesTheRequestedKeyWithoutCheckingContentOrLabel() throws {
        let host = try TaskHarness()
        let cache = ObservationCache(directory: host.folder)
        let context = ScreenContext(screen: host.screen, scope: host.screen, orientation: 1, keyboardCount: 0)
        let metadata: TaskReply = [
            "backend": "apple-native", "screenContext": try jsonObject(JSONEncoder().encode(context)),
            "sessionGeneration": "one", "displayID": UInt64(1), "displayRotation": "rot0",
            "axStatus": "available", "axApplicationBundleId": "test.reader", "sourceTruncated": false,
            "axCleanup": ["connectionLease": ["generation": UUID().uuidString]],
            "screenshotWidth": 780, "screenshotHeight": 1688
        ]
        let editor = node(0, role: "text_view", type: "UITextView", frame: cell, changes: [
            "keyboardFocus": true, "textState": "nonempty", "value": "Trees",
            "nativeAttributes": ["2006": "Trees", "5003": "UITextView"]
        ])
        for (index, label) in ["搜索", "Send", "Return"].enumerated() {
            let key = node(1, role: "key", type: "UIAccessibilityElementKBKey",
                           frame: CGRect(x: 295, y: 926, width: 90, height: 44), label: label)
            _ = try cache.store(CapturedObservation(nodes: [editor, key], metadata: metadata, screenshot: Data([1])))
            for value in ["Trees", "Other"] {
                let action = try DeviceAction(operation: "press", request: [
                    "key": "return", "reference": "o\(index + 1)", "expectedText": value,
                    "taskSearchReturn": true, "searchSubmission": true, "includeTaskFrame": true
                ], allowScreenText: true)
                let bound = try cache.resolveTarget(for: action)
                XCTAssertEqual(bound.textEditor?.role, "text_view")
                XCTAssertNil(bound.focusPoint)
                XCTAssertNotNil(bound.keyboardContext)
                XCTAssertEqual(action.fields["key"] as? String, "return")
            }
        }
    }

    func testExpandedGridIsBoundToTheCandidateParentAndClipsItsLastRow() throws {
        let rect = CGRect(x: 20, y: 400, width: 300, height: 155)
        func keyboard(_ type: String, changes: TaskReply = [:]) throws -> SystemKeyboard {
            let grid = node(2, role: "collection_view", type: type, frame: rect, changes: changes)
            let anchor = node(3, role: "cell", type: "TUICandidateCell",
                              frame: CGRect(x: 20, y: 535, width: 50, height: 44), parent: 2,
                              changes: ["identifier": "花"])
            return try XCTUnwrap(SystemKeyboard.project(Array(layout().prefix(2)) + [grid, anchor], screen: screen))
        }
        let projected = try keyboard("TUICandidateCollectionView")
        let grid = try XCTUnwrap(projected.grid)
        XCTAssertEqual(grid.cgRect, rect)
        XCTAssertEqual(projected.cells?.first?.rect.cgRect.maxY, rect.maxY)
        XCTAssertNil(try keyboard("UICollectionView").grid)
        XCTAssertNil(try keyboard("TUICandidateCollectionView", changes: ["nativeElement": ["pid": 30]]).grid)
        let plan = try NativeSwipePlan(candidateGrid: grid, screen: ScreenRect(screen), rotation: "rot0")
        XCTAssertTrue(plan.easeOutForReading)
        XCTAssertEqual(plan.start.0, plan.end.0)
        XCTAssertGreaterThan(plan.start.1, plan.end.1)
    }

    func testCandidateUsesActualNativeShortcutAndNeverItsIndex() throws {
        let native = try XCTUnwrap(SystemKeyboard.project(layout() + [digit("6")], screen: screen))
        XCTAssertTrue(native.pinyin)
        XCTAssertEqual(native.choices, [.init(key: "6", word: "水果")])
        XCTAssertNil(SystemKeyboard.project([layout()[0], digit("3")], screen: screen))
        for rows in [layout(), layout(type: "OtherCell") + [digit("1")], layout() + [digit("1", parent: 0)],
                     layout(attributes: ["visible": false]) + [digit("2")],
                     layout() + [digit("1", attributes: ["externalProcessReference": true])],
                     layout() + [digit("1", attributes: ["hidden": true])], layout() + [digit("0")],
                     layout() + [digit("1"), digit("2")]] {
            XCTAssertEqual(SystemKeyboard.project(rows, screen: screen)?.choices, [])
        }
        let ambiguous = SystemKeyboard(pinyin: true, choices: [.init(key: "3", word: "海"), .init(key: "3", word: "湖")])
        XCTAssertNil(ambiguous.prefix(of: "海水"[...]))
    }

    func testFloatingShortcutIsMetadataOfTheVisibleCandidate() {
        let strip = node(1, role: "unknown", type: "UIKeyboardCandidateInlineFloatingView", frame: cell)
        let candidate = node(2, role: "cell", type: "TUICandidateCell", frame: cell, parent: 1,
                             changes: ["identifier": "水果"])
        let label = digit("4", attributes: ["visible": false])
        let nodes = [layout()[0], strip, candidate, label]
        let keyboard = SystemKeyboard.project(nodes, screen: screen)
        XCTAssertEqual(keyboard?.choices, [.init(key: "4", word: "水果")])
        XCTAssertEqual(SystemKeyboard.project(layout() + [label], screen: screen)?.choices, [])
        let other = digit("7", attributes: ["visible": false])
        XCTAssertEqual(SystemKeyboard.project(nodes + [other], screen: screen)?.choices, [])
        let concealed = digit("4", attributes: ["visible": false, "hidden": true])
        XCTAssertEqual(SystemKeyboard.project(Array(nodes.dropLast()) + [concealed], screen: screen)?.choices, [])
    }

    func testMissingChildrenNeedOneVisibleSystemHighlightForSpace() throws {
        let nodes = layout(attributes: ["attributeSource": "axp-semantic-supplement"])
        let blue: [UInt8] = [60, 116, 251]
        let plain = try screenPNG()
        let highlighted = try screenPNG(patches: [(cell, blue)])
        let choice = SystemKeyboard.project(nodes, screen: screen, png: highlighted)
        XCTAssertEqual(choice?.choices, [.init(key: " ", word: "水果")])
        XCTAssertEqual(SystemKeyboard.project(nodes, screen: screen, png: plain)?.choices, [])
        XCTAssertEqual(SystemKeyboard.project(nodes + [nodes[2]], screen: screen, png: highlighted)?.choices, [])
        XCTAssertEqual(SystemKeyboard.project(nodes, screen: screen, png: Data([0]))?.choices, [])
        XCTAssertNil(SystemKeyboard.project(nodes + [nodes[0]], screen: screen, png: highlighted))
    }

    func testUnnumberedCandidatesAndExpanderBelongToTheCurrentKeyboard() {
        func arrow(_ type: String, _ changes: TaskReply = [:]) -> AXNode {
            node(3, role: "button", type: type, frame: CGRect(x: 302, y: 83, width: 42, height: 42),
                 label: "More", changes: changes)
        }
        let kind = "TUICandidateArrowButton"
        let strip = SystemKeyboard.project(layout() + [arrow(kind)], screen: screen)
        XCTAssertEqual(strip?.cells?.first?.word, "水果")
        XCTAssertEqual(strip?.cells?.first?.rect.cgRect, cell)
        XCTAssertEqual(strip?.expand?.cgRect.midX, 323)
        for item in [arrow("UIButton"), arrow(kind, ["hidden": true]),
                     arrow(kind, ["nativeElement": ["pid": 143]])] {
            XCTAssertNil(SystemKeyboard.project(layout() + [item], screen: screen)?.expand)
        }
        XCTAssertNil(SystemKeyboard.project(layout(type: "ListRow") + [arrow(kind)], screen: screen)?.cells)
    }

    func testCandidateHintsNeverFilterOrChangeRequestedText() throws {
        let base: TaskReply = ["reference": "o3:e1", "includeTaskFrame": true, "text": "4", "expectedText": "he",
                               "taskSearchCandidate": "河", "textMethod": "keys", "mode": "insert",
                               "taskSearchEdit": true]
        let changes: [TaskReply] = [["text": "0"], ["text": "44"], ["text": "a"], ["mode": "replace"],
                                    ["expectedText": ""], ["taskSearchEdit": false], ["textMethod": "paste"],
                                    ["reference": "o3"], ["includeTaskFrame": false]]
        for change in changes {
            let request = base.merging(change) { $1 }
            let action = try DeviceAction(operation: "type", request: request, allowScreenText: true)
            for name in ["text", "mode", "textMethod"] {
                XCTAssertEqual(action.fields[name] as? String, request[name] as? String)
            }
        }
    }
}

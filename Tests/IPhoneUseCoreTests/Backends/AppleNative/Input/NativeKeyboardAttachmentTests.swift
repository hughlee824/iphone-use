import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class NativeKeyboardAttachmentTests: XCTestCase {
    private let context = screenTestContext()
    private let lease = UUID().uuidString
    private func editor(id: String = "17", top: Double = 100) -> AXNode {
        AXNode(index: 0, parent: nil, role: "text_field", attributes: [
            "frame": ["x": 20, "y": top, "width": 350, "height": 44], "keyboardFocus": true,
            "nativeElement": ["pid": 4, "objectID": id]
        ])
    }

    private func frame(_ png: Data, _ nodes: [AXNode], generation: String? = nil) throws -> CapturedObservation {
        CapturedObservation(nodes: nodes, metadata: [
            "axStatus": "available", "axApplicationBundleId": "test.app",
            "screenContext": try jsonObject(JSONEncoder().encode(context)),
            "axCleanup": ["connectionLease": ["generation": generation ?? lease]]
        ], screenshot: png)
    }

    func testSemanticFocusSurvivesLayoutChangeAndRequiresOriginalEditorAndLease() throws {
        let png = try screenPNG()
        let source = try frame(png, [editor()])
        let original = try XCTUnwrap(NativeTextResponder(source))
        XCTAssertTrue(try original.sameEditor(as: NativeTextResponder(frame(png, [editor(top: 250)]))))
        XCTAssertFalse(try original.sameEditor(as: NativeTextResponder(frame(png, [editor(id: "18")]))))
        XCTAssertFalse(try original.sameEditor(as: NativeTextResponder(frame(png, [editor()], generation: "retired"))))
        XCTAssertFalse(try original.sameEditor(as: NativeTextResponder(frame(png, [editor(), editor()]))))
        XCTAssertFalse(try original.sameEditor(as: NativeTextResponder(frame(png, []))))
    }

    func testKeyboardReferenceGrammarIsIndependentOfEditorRoleAndInputMethod() throws {
        for method in ["auto", "paste", "keys", "touch-paste"] {
            let fields = ["reference": "o1:e2", "text": "x", "mode": "insert", "textMethod": method]
            XCTAssertThrowsError(try DeviceAction(operation: "type", request: fields, allowScreenText: true)) {
                XCTAssertEqual(($0 as? IPhoneUseError)?.code, "invalid_reference")
            }
        }
        let runner = ["reference": "o1:e2", "text": "x", "mode": "insert"]
        XCTAssertNoThrow(try DeviceAction(operation: "type", request: runner))
    }

    func testOnlyExplicitFieldBoundsRequestPixelComparison() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ObservationCache(directory: directory)
        func node(_ index: Int, focused: Bool) -> AXNode {
            var attrs = editor(id: String(index + 1), top: Double(100 + 60 * index)).attributes
            attrs["attributeSource"] = "axp-native-snapshot"
            attrs["keyboardFocus"] = focused
            return AXNode(index: index, parent: nil, role: "text_field", attributes: attrs)
        }
        let source = try frame(screenPNG(), [node(0, focused: true), node(1, focused: false)])
        var metadata = source.metadata
        metadata["backend"] = "apple-native"; metadata["screenshotWidth"] = 390; metadata["screenshotHeight"] = 844
        func store() throws {
            let capture = CapturedObservation(nodes: source.nodes, metadata: metadata, screenshot: source.screenshot)
            _ = try cache.store(capture)
        }
        func resolve(_ ref: String, field: String? = nil) throws -> ObservedTarget {
            var fields: [String: Any] = ["reference": ref, "text": "abc", "mode": "insert"]
            fields["fieldRect"] = field
            return try cache.resolveTarget(for: DeviceAction(operation: "type", request: fields, allowScreenText: true))
        }
        try store()
        let target = try resolve("o1")
        XCTAssertNil(target.geometry)
        XCTAssertNotNil(target.keyboardContext)
        XCTAssertEqual(target.textEditor?.objectID, "1")
        XCTAssertNil(target.textGuard)
        XCTAssertNotNil(try resolve("o1", field: "20,100,350,44").textFieldGuard)
        metadata["screenshotHeight"] = 500
        try store()
        XCTAssertNoThrow(try resolve("o2"))
        XCTAssertThrowsError(try resolve("o1"))
    }

    func testKeyboardCommandsAddressTheSystemKeyboardOnAnyCurrentObservation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ObservationCache(directory: directory)
        let source = try frame(screenPNG(), [editor()])
        for status in ["available", "partial", "unavailable"] {
            for nodes in [[editor()], [editor(top: -80)], [editor(), editor()], []] {
                var metadata = source.metadata
                metadata["backend"] = "apple-native"
                metadata["axStatus"] = status
                let capture = CapturedObservation(nodes: nodes, metadata: metadata, screenshot: source.screenshot)
                let ref = try XCTUnwrap(cache.store(capture)["observation"] as? String)
                let commands: [(String, TaskReply)] = [
                    ("type", ["text": "hello", "mode": "append"]),
                    ("type", ["text": "hello", "mode": "replace"]),
                    ("type", ["text": "hello", "mode": "insert"]),
                    ("press", ["key": "return"]), ("press", ["key": "backspace"])
                ]
                for (operation, args) in commands {
                    var fields = args
                    fields["reference"] = ref
                    let action = try DeviceAction(operation: operation, request: fields, allowScreenText: true)
                    let target = try cache.resolveTarget(for: action)
                    XCTAssertNotNil(target.keyboardContext)
                    XCTAssertNil(target.textGuard)
                    XCTAssertNil(target.geometry)
                }
            }
        }
    }
}

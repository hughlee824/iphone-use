import XCTest
import AppleNativeBridge
@testable import IPhoneUseCore

final class NativeTextReplacementTests: XCTestCase {
    private let request = NativeTextReplacement(device: "fixture-\(UUID().uuidString)", pid: 1, objectID: "3",
                                                text: "🍉7", offset: 2)

    private func owner() throws -> SessionDeviceLock {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try SessionPaths.secureDirectory(root)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try SessionDeviceLock(root: root, device: request.device)
    }

    func testOnlyAnExplicitUnavailableReplyPermitsAnotherTransport() throws {
        let lease = try owner()
        let cases: [(String, ASAXEditState)] = [
            ("printf '\\000'", .unavailable), ("printf '\\002'", .valueSent), ("printf '\\003'", .selectionSent),
            ("printf '\\003\\003'", .attempted), ("printf '\\377'", .attempted),
            ("printf '\\000'; exit 1", .attempted), ("exit 0", .attempted)
        ]
        for (reply, expected) in cases {
            let result = request.send(ownership: lease, cancelled: { false },
                                      executable: URL(fileURLWithPath: "/bin/sh"),
                                      prefix: ["-c", "cat <&1 >/dev/null; " + reply])
            XCTAssertEqual(result, expected, reply)
        }
    }

    func testCancellationBeforeAndAfterHandoff() throws {
        let lease = try owner()
        let shell = URL(fileURLWithPath: "/bin/sh"), script = ["-c", "cat <&1 >/dev/null; exec sleep 3"]
        XCTAssertEqual(request.send(ownership: lease, cancelled: { true }, executable: shell, prefix: script),
                       .unavailable)
        var calls = 0
        let result = request.send(ownership: lease, cancelled: {
            calls += 1
            return calls > 1
        }, executable: shell, prefix: script)
        XCTAssertEqual(result, .attempted)
        XCTAssertThrowsError(try NativeTextReplacement.selected(result))
    }

    func testMissingCharacterOrPartialGraphemeCannotServeAsAnAXAnchor() {
        for offset in [-1, 0, 1, 2, 3, 4, 5, 6] {
            let bad = NativeTextReplacement(device: "unavailable", pid: 1, objectID: "1",
                                            text: "🛸e\u{301}名", offset: offset)
            XCTAssertEqual(bad.apply(), .unavailable)
        }
    }
}

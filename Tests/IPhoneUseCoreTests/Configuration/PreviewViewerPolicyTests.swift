import XCTest
@testable import IPhoneUseCore

final class PreviewViewerPolicyTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("viewer-\(UUID().uuidString)")
    private var environment: [String: String] { ["IPHONE_USE_CONFIG_DIR": root.path] }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
        try super.tearDownWithError()
    }

    private func policy(_ extra: [String: String] = [:], prewarm: Bool? = nil, viewer: Bool? = nil,
                        tty: Bool = false, display: Bool = true, mode: ControlMode = .standard) -> PreviewViewerPolicy {
        PreviewViewerPolicy(prewarm: prewarm, viewer: viewer, mode: mode,
                            environment: environment.merging(extra) { $1 }, terminal: tty, localDisplay: display)
    }

    func testStandaloneTaskUsesPrivateFramesWhenPipedAndNeverForcesAWindow() {
        func task(_ extra: [String: String] = [:], prewarm: Bool? = nil) -> PreviewViewerPolicy {
            PreviewViewerPolicy(prewarm: prewarm, viewer: nil, environment: environment.merging(extra) { $1 },
                                terminal: false, localDisplay: true, taskFrames: true)
        }
        XCTAssertTrue(task().prewarm)
        XCTAssertFalse(task().showViewer)
        XCTAssertFalse(task(prewarm: false).prewarm)
        XCTAssertFalse(task(["IPHONE_USE_CODEX_INTERACTIVE": "0"]).prewarm)
        XCTAssertFalse(task(["IPHONE_USE_MANAGED_VIEWER": "0"]).prewarm)
        XCTAssertFalse(task(["SSH_CONNECTION": "1"]).prewarm)
        XCTAssertFalse(task(["CI": "1"]).prewarm)
        XCTAssertTrue(task(["SSH_CONNECTION": "1"], prewarm: true).prewarm)
        XCTAssertFalse(task(["SSH_CONNECTION": "1"], prewarm: true).showViewer)
        XCTAssertFalse(policy().prewarm)
    }

    func testInteractiveDefaultsAndLegacyCompatibility() {
        let legacy = ["IPHONE_USE_CODEX_INTERACTIVE": "1"]
        let current = ["IPHONE_USE_CODEX_INTERACTIVE": "1", "IPHONE_USE_MANAGED_VIEWER": "1"]
        XCTAssertTrue(policy(current).prewarm)
        XCTAssertTrue(policy(current).showViewer)
        XCTAssertTrue(policy(legacy).prewarm)
        XCTAssertFalse(policy(legacy, tty: true).showViewer)
        XCTAssertTrue(policy(tty: true).showViewer)
        XCTAssertFalse(policy().prewarm)
        XCTAssertFalse(policy(prewarm: true).showViewer)
        XCTAssertTrue(policy(viewer: true).showViewer)
        XCTAssertTrue(policy(viewer: true).prewarm)
        XCTAssertFalse(policy(current, prewarm: false).showViewer)
        XCTAssertFalse(policy(current, viewer: false).showViewer)
        XCTAssertTrue(policy(current, viewer: false).prewarm)
        XCTAssertFalse(policy(["IPHONE_USE_CODEX_INTERACTIVE": "0", "IPHONE_USE_MANAGED_VIEWER": "1"]).prewarm)
        let hidden = policy(["IPHONE_USE_CODEX_INTERACTIVE": "1", "IPHONE_USE_MANAGED_VIEWER": "0"], tty: true)
        XCTAssertTrue(hidden.prewarm)
        XCTAssertFalse(hidden.showViewer)
    }

    func testRunnerUsesManagedClientsAndPreservesLegacyBrowserOwnership() throws {
        let legacy = ["IPHONE_USE_CODEX_INTERACTIVE": "1"]
        let managed = ["IPHONE_USE_CODEX_INTERACTIVE": "1", "IPHONE_USE_MANAGED_VIEWER": "1"]
        let hidden = ["IPHONE_USE_CODEX_INTERACTIVE": "1", "IPHONE_USE_MANAGED_VIEWER": "0"]
        let disabled = ["IPHONE_USE_CODEX_INTERACTIVE": "0", "IPHONE_USE_MANAGED_VIEWER": "0"]
        XCTAssertTrue(policy(tty: true, mode: .runner).showViewer)
        XCTAssertFalse(policy(mode: .runner).prewarm)
        XCTAssertTrue(policy(viewer: true, mode: .runner).showViewer)
        for tty in [true, false] {
            XCTAssertFalse(policy(legacy, tty: tty, mode: .runner).prewarm)
            XCTAssertFalse(policy(legacy, tty: tty, mode: .runner).showViewer)
            XCTAssertTrue(policy(managed, tty: tty, mode: .runner).showViewer)
            XCTAssertTrue(policy(hidden, tty: tty, mode: .runner).prewarm)
            XCTAssertFalse(policy(hidden, tty: tty, mode: .runner).showViewer)
            XCTAssertFalse(policy(disabled, tty: tty, mode: .runner).prewarm)
            XCTAssertFalse(policy(managed, prewarm: false, tty: tty, mode: .runner).showViewer)
        }
        _ = try PreviewConfiguration(environment: environment).setViewer("off")
        XCTAssertFalse(policy(managed, mode: .runner).showViewer)
        XCTAssertTrue(policy(managed, viewer: true, mode: .runner).showViewer)
    }

    func testBrowserClientsSuppressAutomaticStartupBeforeOptOutOrExplicitPreview() {
        let shell = ["IPHONE_USE_CODEX_INTERACTIVE": "0", "IPHONE_USE_MANAGED_VIEWER": "0"]
        for tty in [true, false] {
            let result = policy(shell, tty: tty)
            XCTAssertFalse(result.prewarm)
            XCTAssertFalse(result.showViewer)
            let background = policy(shell, prewarm: true, tty: tty)
            XCTAssertTrue(background.prewarm)
            XCTAssertFalse(background.showViewer)
        }
        XCTAssertTrue(policy(tty: true).showViewer)
    }

    func testBackgroundPrewarmWithoutLocalViewer() {
        for key in ["CI", "SSH_TTY", "SSH_CLIENT", "SSH_CONNECTION"] {
            let result = policy([key: "1", "IPHONE_USE_CODEX_INTERACTIVE": "1", "IPHONE_USE_MANAGED_VIEWER": "1"])
            XCTAssertTrue(result.prewarm)
            XCTAssertFalse(result.showViewer)
            XCTAssertFalse(policy([key: "1"], tty: true).showViewer)
        }
        XCTAssertFalse(policy(tty: true, display: false).showViewer)
        XCTAssertFalse(policy(viewer: true, display: false).showViewer)
    }

    func testPreferencesStayIndependentAndExplicitFlagOverridesOff() throws {
        let config = try PreviewConfiguration(environment: environment)
        XCTAssertEqual(try config.getViewer()["viewer"] as? String, "auto")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        _ = try config.set(port: 9876)
        let port = try Data(contentsOf: root.appendingPathComponent("preview.json"))
        _ = try config.setViewer("off")
        XCTAssertFalse(policy(tty: true).showViewer)
        XCTAssertTrue(policy(tty: true).prewarm)
        XCTAssertTrue(policy(viewer: true).showViewer)
        XCTAssertThrowsError(try config.setViewer("on"))
        XCTAssertEqual(try config.getViewer()["viewer"] as? String, "off")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("preview.json")), port)
        let permissions = try FileManager.default.attributesOfItem(
            atPath: root.appendingPathComponent("viewer.json").path)
        XCTAssertEqual((permissions[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        _ = try config.setViewer("auto")
        XCTAssertTrue(policy(tty: true).showViewer)
    }

    func testInvalidPreferenceDoesNotBlockControlOrExposeWindow() throws {
        let config = try PreviewConfiguration(environment: environment)
        try SessionPaths.secureDirectory(root)
        let file = root.appendingPathComponent("viewer.json")
        for invalid in ["{}", #"{"version":2,"viewer":"auto"}"#, #"{"version":1,"viewer":"auto","port":1}"#,
                        #"{"version":1,"viewer":true}"#, #"{"version":1,"viewer":"invalid"}"#] {
            try Data(invalid.utf8).write(to: file)
            XCTAssertThrowsError(try config.getViewer())
            XCTAssertThrowsError(try config.setViewer("off"))
            XCTAssertTrue(policy(tty: true).prewarm)
            XCTAssertFalse(policy(tty: true).showViewer)
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), invalid)
        }
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: root.appendingPathComponent("absent"))
        XCTAssertThrowsError(try config.setViewer("off"))
        XCTAssertFalse(policy(tty: true).showViewer)
    }
}

import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

extension NativeCaptureTests {
    func testFullStatusUsesOneOwnerScopedMediaReply() throws {
        let owner = UUID().uuidString
        let client = try PreviewCaptureClient(device: UUID().uuidString, recordingOwner: owner)
        defer { try? FileManager.default.removeItem(at: client.directory) }
        let backend = AppleDeviceBackend(
            config: HostConfiguration(session: "s" + String(repeating: "b", count: 32),
                                      device: client.device, xctestrun: "fixture", idleTimeoutSeconds: 180),
            paths: SessionPaths(directory: client.directory), axpReader: nil)
        backend.independentMedia = client
        let absent = try backend.status()
        XCTAssertEqual((absent["preview"] as? [String: String])?["state"], "unavailable")
        XCTAssertEqual((absent["recording"] as? [String: String])?["state"], "idle")

        let server = try JSONServer(path: client.directory.appendingPathComponent("ipc.sock").path)
        defer { server.stopAccepting() }
        let ready = expectation(description: "capture client connected to test listener")
        server.onRequest = { request, reply in
            XCTAssertEqual(request["owner"] as? String, owner)
            XCTAssertEqual(request["op"] as? String, "status")
            let id = request["id"] as? String ?? ""
            reply(["ok": true, "id": id, "result": [
                "recording": ["recordingID": id], "preview": ["generation": id]
            ]], {})
        }
        server.start { ready.fulfill() }
        wait(for: [ready], timeout: 3)
        let status = try backend.status()
        let generation = try XCTUnwrap((status["preview"] as? [String: String])?["generation"])
        XCTAssertNotNil(UUID(uuidString: generation))
        XCTAssertEqual((status["recording"] as? [String: String])?["recordingID"], generation)
    }

    func testActionRecoveryMatchesFullStatusAcrossControlStates() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let backend = AppleDeviceBackend(
            config: HostConfiguration(session: "s" + String(repeating: "b", count: 32),
                                      device: "fixture", xctestrun: "fixture", idleTimeoutSeconds: 180),
            paths: SessionPaths(directory: path), axpReader: nil)
        func compare() throws {
            let narrow = try backend.recoveryStatus()
            let fields = Set(["controlAvailable", "controlErrorCode", "controlError", "recovery",
                              "sessionClosing", "hidState"])
            XCTAssertEqual(Set(narrow.keys), fields)
            let full = try backend.status().filter { fields.contains($0.key) }
            XCTAssertEqual(try jsonData(narrow), try jsonData(full))
        }
        try compare()
        let hid = NativeHIDAdapter(transport: ScriptedTransport(), cancellation: backend.cancellation)
        try hid.prepare()
        backend.hid = hid
        try compare()
        backend.cancelCurrent()
        try compare()
        backend.stopped = true
        XCTAssertThrowsError(try backend.recoveryStatus())
        XCTAssertThrowsError(try backend.status())
    }

    func testInputRejectsChangedDisplayUUIDEvenWhenPixelsAndNumericIDMatch() throws {
        let png = try screenPNG(width: 12, height: 18)
        let display = try NativeDisplay(display())
        let guardValue = try ScreenGuard(
            png: png, context: display.context, rects: [display.screen], policy: .init())
        let context = try jsonObject(JSONEncoder().encode(display.context))
        func check(_ uniqueID: String) throws {
            _ = try NativeInputPreflight.check(
                guard: guardValue, displayID: display.id, displayUniqueID: "outer",
                deadline: 8, maximumCaptures: 1, now: { 0 }, capture: {
                    CapturedObservation(nodes: [], metadata: ["displayID": display.id,
                        "displayUniqueID": uniqueID, "screenContext": context], screenshot: png)
                })
        }
        XCTAssertNoThrow(try check("outer"))
        XCTAssertThrowsError(try check("inner")) {
            XCTAssertEqual(($0 as? ActionFailure)?.possiblyExecuted, false)
            XCTAssertEqual(($0 as? ActionFailure)?.result?["screenContextChanged"] as? Bool, true)
        }
    }

    func testControlUsesOwnScreenshotsWithoutMediaOrLockGateAndRejectsWrongGeometry() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try SessionPaths.secureDirectory(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let backend = AppleDeviceBackend(
            config: HostConfiguration(session: "s" + String(repeating: "b", count: 32),
                                      device: "fixture", xctestrun: "fixture", idleTimeoutSeconds: 180),
            paths: SessionPaths(directory: directory), axpReader: nil)
        let transport = ScriptedTransport()
        let hid = NativeHIDAdapter(transport: transport, cancellation: backend.cancellation)
        try hid.prepare(); backend.hid = hid
        var locked = false, screenshots = 0
        var png = try screenPNG(width: 12, height: 18)
        backend.cli = AppleDeviceCLI(device: "fixture", cancellation: backend.cancellation, reader: {
            if $0.last == "lockState" { return ["passcodeRequired": locked] }
            if $0.last == "displays" { return self.display() }
            screenshots += 1
            try png.write(to: URL(fileURLWithPath: try XCTUnwrap($0.last)))
            return [:]
        })
        XCTAssertTrue(backend.controlStatus().available)
        XCTAssertNoThrow(try backend.checkInputAvailability())
        let observation = try backend.observe()
        XCTAssertEqual(observation.screenshot, png)
        XCTAssertEqual(observation.metadata["captureSource"] as? String, "coredevice_screenshot")
        XCTAssertEqual(transport.requests.count, 1, "Only HID preparation; no media inventory or preview request")
        XCTAssertTrue(transport.sends.isEmpty)
        locked = true
        XCTAssertEqual(try backend.observe().screenshot, png)
        XCTAssertEqual(screenshots, 2)
        locked = false; png = try screenPNG(width: 18, height: 12)
        XCTAssertThrowsError(try backend.observe()) {
            XCTAssertEqual(($0 as? IPhoneUseError)?.code, "native_screenshot_geometry_conflict")
        }
        backend.cancelCurrent()
        XCTAssertThrowsError(try backend.checkInputAvailability())
        XCTAssertFalse(backend.controlStatus().available)
    }
}

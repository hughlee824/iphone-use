import Foundation
import XCTest
import AppleNativeBridge
@testable import IPhoneUseCore

private final class RegistrationTransport: NativeTransport {
    var services: [[String: Any]] = []
    var inventoryCount = 0
    var nextInventory: [[String: Any]]?
    var creations = 0, removals = 0
    var reports: [Data] = []
    var destinations: [UInt64] = []
    var normalizedProduct: String?
    var hideCreatedService = false
    var loseCreateReply = false
    var closed = false
    var disconnectAfterStatus = false
    var diagnostics: [String: Any] {
        defer { if disconnectAfterStatus { closed = true } }
        return ["locallyClosed": closed]
    }

    func request(_ message: [String: Any], timeout: TimeInterval) throws -> [String: Any] {
        guard !closed else { throw RegisteredKeyboard.invalid }
        let payload = try XCTUnwrap(message["payload"] as? [String: Any])
        if payload["connectedServices"] != nil {
            inventoryCount += 1
            defer { if let nextInventory { services = nextInventory } }
            return ["connectedServices": services]
        }
        let create = try XCTUnwrap(payload["createService"] as? [String: Any])
        let service = try XCTUnwrap(create["_0"] as? [String: Any])
        let id = try XCTUnwrap(service["_ServiceID"] as? ASNativeUnsigned).value
        XCTAssertEqual(id, 0x100002001)
        creations += 1
        let product = try XCTUnwrap(service["Product"] as? String)
        if !hideCreatedService {
            services.append(["_ServiceID": id, "Product": normalizedProduct ?? product])
        }
        if loseCreateReply { throw TransportError(description: "Create reply lost", possiblySent: true) }
        return ["serviceID": id]
    }
    func send(_ message: [String: Any], timeout: TimeInterval) throws {
        guard !closed else { throw RegisteredKeyboard.invalid }
        let payload = try XCTUnwrap(message["payload"] as? [String: Any])
        if let remove = payload["removeService"] as? [String: Any] {
            XCTAssertEqual((remove["_0"] as? ASNativeUnsigned)?.value, 0x100002001)
            removals += 1
            services.removeAll { ($0["_ServiceID"] as? NSNumber)?.uint64Value == RegisteredKeyboard.requestedID }
            return
        }
        let send = try XCTUnwrap(payload["send"] as? [String: Any])
        destinations.append(try XCTUnwrap(send["_1"] as? ASNativeUnsigned).value)
        reports.append(try XCTUnwrap(send["_0"] as? Data))
    }
    func cancel() { closed = true }
}

extension NativeEditorClipboardTests {
    func testFirstEditRegistersOnceWithoutFocusReadsForKeysOrPaste() throws {
        for paste in [false, true] {
            let transport = RegistrationTransport()
            transport.services = KeyboardTransport().services
            let clipboard = TouchPasteTestIO()
            let worker = try editorWorker(search: true)
            let host = try makeHost(worker, clipboard: clipboard, transport: transport, policy: .replace)
            let backend = try XCTUnwrap(host.backend as? AppleDeviceBackend)
            let hid = try XCTUnwrap(backend.hid)
            hid.registeredKeyboard = RegisteredKeyboard(transport: transport)
            let source = try host.backend.observe()
            let ref = try XCTUnwrap(host.observations.store(source)["observation"] as? String)
            let reply = try issue(host, "type-with-method", [
                "reference": ref, "mode": "insert", "text": "abc", "textMethod": paste ? "paste" : "keys"
            ])
            let facts = try XCTUnwrap(reply["result"] as? TaskReply)
            let reads = try XCTUnwrap(facts["preInputChecks"] as? [TaskReply])
            XCTAssertEqual(transport.creations, 1)
            XCTAssertTrue(reads.isEmpty)
            XCTAssertEqual(facts["keyboardReleaseQueued"] as? Bool, true)
            XCTAssertEqual(clipboard.writes, paste ? 1 : 0)
        }
    }
}

final class RegisteredKeyboardTests: XCTestCase {
    func testRegistrationIsColdUntilARealKeyAndIsReusedAcrossPreparations() throws {
        let transport = RegistrationTransport()
        transport.services = KeyboardTransport().services
        let hid = NativeHIDAdapter(transport: transport, cancellation: NativeCancellation())
        try hid.prepare()
        hid.registeredKeyboard = RegisteredKeyboard(transport: transport)
        try hid.prepareKeyboard()
        try hid.prepareKeyboard()
        XCTAssertFalse(hid.keyboardUsed)
        XCTAssertTrue(transport.reports.isEmpty)
        try hid.sendKeys([0xe0])
        try hid.sendKeys([])
        XCTAssertFalse(hid.keyboardUsed)
        _ = try hid.type([[0x04]])
        try hid.prepareKeyboard()
        XCTAssertTrue(hid.keyboardUsed)
        XCTAssertEqual(transport.creations, 1)
        XCTAssertEqual(transport.reports.count, 4)
        _ = hid.closeKeyboard()
        XCTAssertFalse(hid.keyboardUsed)
        XCTAssertEqual(transport.removals, 1)
    }

    private func prepared(_ old: RegistrationTransport) throws -> NativeHIDAdapter {
        old.services = KeyboardTransport().services
        let input = NativeHIDAdapter(transport: old, cancellation: NativeCancellation())
        try input.prepare()
        input.registeredKeyboard = RegisteredKeyboard(transport: old)
        try input.prepareKeyboard()
        old.closed = true
        return input
    }

    func testTerminalHIDWithKeyboardChecksTwiceAndRegistersOnlyOnFutureDemand() throws {
        let old = RegistrationTransport(), fresh = RegistrationTransport()
        let input = try prepared(old)
        fresh.services = KeyboardTransport().services
        let replacement = try NativeHIDRecovery.replace(input, display: nil) { fresh }
        XCTAssertEqual(replacement.facts["previousKeyboard"] as? String, "absent_in_new_inventories")
        XCTAssertEqual(fresh.inventoryCount, 2)
        XCTAssertFalse(replacement.adapter.keyboardReady)
        XCTAssertEqual(fresh.creations, 0)
        XCTAssertTrue(fresh.reports.isEmpty && old.reports.isEmpty)
        XCTAssertEqual(fresh.removals + old.removals, 0)
        try replacement.adapter.prepareKeyboard()
        XCTAssertEqual(fresh.creations, 1)
        XCTAssertEqual(old.creations, 1)
        XCTAssertTrue(replacement.adapter.keyboardReady)
    }

    func testAmbiguousOrChangedInventoryClosesCandidateWithoutCleanupOrTyping() throws {
        let ordinary = KeyboardTransport().services
        let old = RegistrationTransport()
        let input = try prepared(old)
        var renamed = try XCTUnwrap(old.services.last)
        renamed["_ServiceID"] = 54321
        var changed = ordinary
        changed[0]["_ServiceID"] = 333
        for bad in [old.services, ordinary + [renamed], ordinary + [[:]], ordinary + [ordinary[1]], changed] {
            let fresh = RegistrationTransport()
            fresh.services = ordinary
            fresh.nextInventory = bad
            XCTAssertThrowsError(try NativeHIDRecovery.replace(input, display: nil) { fresh })
            XCTAssertTrue(fresh.closed)
            XCTAssertEqual(fresh.creations + fresh.removals + old.removals, 0)
            XCTAssertTrue(fresh.reports.isEmpty)
        }
    }

    func testRecoveryCannotMaskAmbiguousRegistrationCancellationOrUnreleasedInput() throws {
        let old = RegistrationTransport()
        let input = try prepared(old)
        let mutations: [(NativeHIDAdapter) -> Void] = [
            { $0.keysDown = true }, { $0.contact = (5, 8) }, { $0.inputUncertain = true },
            { $0.releaseUncertain = true }, { $0.keyboardID = nil }, { $0.cancellation.cancel() }
        ]
        for change in mutations {
            let channel = RegistrationTransport(), candidate = try prepared(channel)
            change(candidate)
            XCTAssertThrowsError(try NativeHIDRecovery.replace(candidate, display: nil) {
                XCTFail("Unsafe replacement")
                return RegistrationTransport()
            })
        }
        old.closed = false
        XCTAssertThrowsError(try NativeHIDRecovery.replace(input, display: nil) {
            XCTFail("Healthy control should remain untouched")
            return RegistrationTransport()
        })
        XCTAssertFalse(old.closed)
    }

    func testPreparationReportsOnlyTheCurrentRegistrationAttempt() throws {
        for warm in [true, false] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let paths = SessionPaths(directory: root.appendingPathComponent("session"))
            try SessionPaths.secureDirectory(paths.directory)
            addTeardownBlock { try? FileManager.default.removeItem(at: root) }
            let config = HostConfiguration(
                session: "s" + String(repeating: "d", count: 32), device: "test",
                xctestrun: "", idleTimeoutSeconds: 180, backend: "apple-native")
            let backend = AppleDeviceBackend(config: config, paths: paths, axpReader: nil)
            let transport = RegistrationTransport()
            transport.services = KeyboardTransport().services
            let hid = NativeHIDAdapter(transport: transport, cancellation: backend.cancellation)
            try hid.prepare()
            hid.registeredKeyboard = RegisteredKeyboard(transport: transport)
            backend.hid = hid
            let host = SessionHost(config: config, paths: paths, backend: backend)
            if warm {
                _ = try backend.prepareText()
                // Lose the channel between requireHID() and the keyboard readiness check.
                transport.disconnectAfterStatus = true
            } else {
                transport.loseCreateReply = true
            }
            let request = HostRequest([
                "id": UUID().uuidString, "op": "text-prepare", "version": 1, "session": config.session
            ], config: config) { _, _ in XCTFail("Unexpected request rejection") }
            XCTAssertTrue(request.validate())
            let execution = HostRequestExecution(host: host, admission: request)
            execution.run()
            let reply = execution.response
            let facts = try XCTUnwrap(reply["result"] as? [String: Any])
            let keyboard = try XCTUnwrap(facts["keyboard"] as? [String: Any])
            XCTAssertEqual(keyboard["serviceMayExist"] as? Bool, true)
            XCTAssertEqual(facts["controlErrorCode"] as? String, "native_hid_disconnected")
            XCTAssertEqual(reply["outcome"] as? String, warm ? "not_dispatched" : "unknown")
            XCTAssertEqual(transport.creations, 1)
            XCTAssertTrue(transport.reports.isEmpty)
        }
    }

    func testPasteSendsModifierShortcutAndReleaseOnRegisteringConnection() throws {
        var now = 0.0
        let direct = RegistrationTransport()
        direct.services = KeyboardTransport().services
        let hid = NativeHIDAdapter(transport: direct, cancellation: NativeCancellation(),
                                   wait: { now += $0 }, uptime: { now })
        try hid.prepare()
        hid.registeredKeyboard = RegisteredKeyboard(transport: hid.transport)
        XCTAssertEqual(hid.keyboardStatus["transport"] as? String, "shared_hid")
        XCTAssertEqual(hid.keyboardStatus["requiresMediaStream"] as? Bool, false)
        try hid.prepareKeyboard()
        try hid.prepareKeyboard()
        XCTAssertEqual(hid.keyboardStatus["prepared"] as? Bool, true)
        XCTAssertEqual(hid.keyboardStatus["requiresMediaStream"] as? Bool, false)
        XCTAssertNil(hid.keyboardStatus["mediaRTPConfirmedAtPrepare"])
        _ = try hid.paste()
        XCTAssertEqual(direct.creations, 1)
        XCTAssertEqual(direct.destinations, Array(repeating: RegisteredKeyboard.requestedID, count: 3))
        XCTAssertEqual(direct.reports.map { Array($0.prefix(31)) }, [[0xe3], [0xe3, 0x19], []].map {
            Array(NativeKeyboard.report($0, timestamp: 0).prefix(31))
        })
        XCTAssertEqual(hid.closeKeyboard()["keyboardRemoveAcknowledged"] as? Bool, true)
        _ = hid.closeKeyboard()
        XCTAssertEqual(direct.removals, 1)
        XCTAssertFalse(direct.closed)
        try hid.prepare()
        try hid.report(contact: false, point: (10, 10))
        XCTAssertEqual(direct.destinations.last, 987)
        XCTAssertThrowsError(try hid.sendKeys([0x04]))
    }

    func testCollisionAndReplacementPreserveForeignKeyboard() throws {
        let transport = RegistrationTransport()
        let occupied: [[String: Any]] = [["_ServiceID": UInt64(0x100002001), "Product": "another owner"]]
        transport.services = occupied
        let first = RegisteredKeyboard(transport: transport)
        XCTAssertThrowsError(try first.prepare())
        XCTAssertEqual(transport.creations, 0)
        XCTAssertFalse(transport.closed)
        XCTAssertEqual(first.close()["keyboardRemovalRequired"] as? Bool, false)

        let secondTransport = RegistrationTransport()
        let second = RegisteredKeyboard(transport: secondTransport)
        _ = try second.prepare()
        secondTransport.services = occupied
        XCTAssertEqual(second.close()["keyboardRemoveAcknowledged"] as? Bool, false)
        XCTAssertEqual(secondTransport.removals, 0)
    }

    func testNormalizedInventoryBindsNewIDToCreateReceiptAndRechecksBeforeRemoval() throws {
        let transport = RegistrationTransport()
        transport.normalizedProduct = "Keyboard"
        let keyboard = RegisteredKeyboard(transport: transport)
        XCTAssertEqual(try keyboard.prepare(), RegisteredKeyboard.requestedID)
        XCTAssertFalse(keyboard.inventoryVerified)
        transport.services[0]["Product"] = "replacement"
        XCTAssertEqual(keyboard.close()["keyboardRemoveAcknowledged"] as? Bool, false)
        XCTAssertEqual(transport.removals, 0)
    }

    func testUnverifiedCreationRetiresSharedConnectionWithoutGuessingOwnership() throws {
        let transport = RegistrationTransport()
        transport.services = KeyboardTransport().services
        let hid = NativeHIDAdapter(transport: transport, cancellation: NativeCancellation())
        try hid.prepare()
        hid.registeredKeyboard = RegisteredKeyboard(transport: transport)
        transport.hideCreatedService = true
        XCTAssertThrowsError(try hid.prepareKeyboard())
        XCTAssertTrue(transport.closed)
        XCTAssertFalse(hid.isAvailable)
        XCTAssertThrowsError(try hid.prepareKeyboard())
        XCTAssertEqual(transport.creations, 1)
        XCTAssertEqual(hid.closeKeyboard()["keyboardRemoveAcknowledged"] as? Bool, false)
        XCTAssertEqual(transport.removals, 0)
    }

    func testLostCreateReplyMakesSharedControlUnavailable() throws {
        let transport = RegistrationTransport()
        transport.services = KeyboardTransport().services
        let hid = NativeHIDAdapter(transport: transport, cancellation: NativeCancellation())
        try hid.prepare()
        hid.registeredKeyboard = RegisteredKeyboard(transport: transport)
        transport.loseCreateReply = true
        XCTAssertThrowsError(try hid.prepareKeyboard()) { error in
            XCTAssertEqual((error as? ActionFailure)?.possiblyExecuted, true)
        }
        XCTAssertFalse(hid.isAvailable)
        XCTAssertThrowsError(try hid.prepareKeyboard())
        XCTAssertEqual(transport.creations, 1)
        XCTAssertEqual(hid.closeKeyboard()["keyboardRemoveAcknowledged"] as? Bool, false)
        XCTAssertEqual(transport.removals, 0)
    }

    func testCreateReplyLostNeverRegistersAgainOrSendsKeys() {
        let transport = RegistrationTransport()
        transport.loseCreateReply = true
        let keyboard = RegisteredKeyboard(transport: transport)
        XCTAssertThrowsError(try keyboard.prepare())
        XCTAssertThrowsError(try keyboard.prepare())
        XCTAssertThrowsError(try keyboard.send(NativeKeyboard.report([0xe3, 0x19], timestamp: 0)))
        XCTAssertEqual(transport.creations, 1)
        XCTAssertTrue(transport.reports.isEmpty)
        XCTAssertEqual(keyboard.close()["keyboardRemoveAcknowledged"] as? Bool, false)
        XCTAssertEqual(transport.removals, 0)
    }
}

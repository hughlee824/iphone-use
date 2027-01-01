import XCTest
@testable import IPhoneUseCore

private final class PasteboardIO: NativeTextPasteboard.PasteboardAccess {
    var items: [NativeTextPasteboard.Item] = []
    var count = 1
    var nonce = "device"
    var writes = 0
    var failWrite = false
    var ignoreCleanup = false
    var onRead: (() -> Void)?
    var cleanupWrites = 0
    func snapshot() throws -> NativeTextPasteboard.Snapshot { .init(changeCount: count, nonce: nonce) }
    func read() throws -> [NativeTextPasteboard.Item] { let value = items; onRead?(); return value }
    func write(_ value: [NativeTextPasteboard.Item], cleanup: Bool) throws {
        if cleanup && ignoreCleanup { cleanupWrites += 1; return }
        writes += 1; items = value; count += 1
        if cleanup { cleanupWrites += 1 }
        if failWrite { throw IPhoneUseError("lost_reply", "Write may have reached device") }
    }
}

private final class PasteboardTransport: NativeTransport {
    var items: [[String: Any]] = []
    var count = 1
    var setCount = 0
    var policies: [String] = []
    var failResolvedRead = false
    func request(_ message: [String: Any], timeout: TimeInterval) throws -> [String: Any] {
        XCTAssertEqual(message["pasteboardName"] as? String, "general")
        let setting = message["command"] as? String == "SET"
        let policy = (message["dataPolicy"] as? [String: Any])?.keys.first
        if let policy { policies.append(policy) }
        if policy == "allResolved", failResolvedRead {
            throw TransportError(description: "Fixture data resolution timed out", possiblySent: true)
        }
        if setting {
            items = (try XCTUnwrap(message["items"] as? [[String: Any]])); count += 1; setCount += 1
        }
        let returnedItems =
            setting || policy == "allPromised" ? items.map { ["types": $0["types"]!, "data": [:]] } : items
        return [
            "command": setting ? "SET_REPLY" : "PULL_REPLY",
            "pasteboard": [
                "items": returnedItems,
                "metadata": ["pasteboardName": "general", "changeCount": count, "nonce": "device"]
            ]
        ]
    }
    func send(_ message: [String: Any], timeout: TimeInterval) throws {
        XCTFail("Clipboard mutations need correlated replies")
    }
    func cancel() {}
}

final class NativeTextPasteboardTests: XCTestCase {

    func testAppleServiceErrorKeepsKnownReasonWithoutPrivateReplyFields() throws {
        for code in [26006, 99999] {
            let reply: [String: Any] = [
                "error": [
                    "domain": "com.apple.dt.CoreDeviceError", "code": code,
                    "userInfo": [
                        "NSLocalizedDescription": "private clipboard text",
                        "NSUnderlyingError": "private nested error"
                    ],
                    "userInfoWithNSSecureCoding": Data("private archive".utf8)
                ],
                "pasteboard": ["items": ["private payload"]]
            ]
            XCTAssertThrowsError(try AppleTextPasteboardIO.snapshotReply(reply, command: "PULL_REPLY")) {
                let error = $0 as? IPhoneUseError
                XCTAssertEqual(error?.code, "native_pasteboard_failed")
                let details = error?.diagnostics["applePasteboardError"] as? [String: Any]
                XCTAssertEqual(details?["domain"] as? String, "com.apple.dt.CoreDeviceError")
                XCTAssertEqual(details?["code"] as? Int, code)
                XCTAssertTrue(String(describing: $0).contains(String(code)))
                if code == 26006 {
                    XCTAssertTrue(
                        String(describing: $0).contains("transient, confidential, or already synchronized"))
                }
                XCTAssertFalse(String(describing: $0).contains("private"))
                XCTAssertFalse(String(describing: error?.diagnostics).contains("private"))
            }
        }
        for error: Any in [
            "private string", ["domain": "private domain", "code": 26006],
            ["domain": "com.apple.dt.CoreDeviceError", "code": "private code"]
        ] {
            XCTAssertThrowsError(
                try AppleTextPasteboardIO.snapshotReply(["error": error], command: "PULL_REPLY")
            ) {
                XCTAssertFalse(String(describing: $0).contains("private"))
                XCTAssertTrue(($0 as? IPhoneUseError)?.diagnostics.isEmpty == true)
            }
        }
    }

    func testIdentityQueriesDoNotResolveDataAndBackupStillRequiresAllFlavors() throws {
        let transport = PasteboardTransport()
        let board = NativeTextPasteboard(
            pasteboardIO: AppleTextPasteboardIO(transport: transport, cancellation: NativeCancellation()),
            policy: .preserve)
        try board.stage("test")
        XCTAssertEqual(
            transport.policies,
            ["allPromised", "allResolved", "allPromised", "allPromised", "allResolved", "allPromised"])
        XCTAssertEqual(board.status["preparationPhase"] as? String, "ready")
        XCTAssertEqual(board.close()["pasteboardRestoreAcknowledged"] as? Bool, true)
    }

    func testMetadataSuccessButUnresolvedOriginalNeverWritesOrClaimsBackup() throws {
        let transport = PasteboardTransport()
        transport.items = [["types": ["public.text", "public.html"], "data": [:]]]
        transport.failResolvedRead = true
        let board = NativeTextPasteboard(
            pasteboardIO: AppleTextPasteboardIO(transport: transport, cancellation: NativeCancellation()),
            policy: .preserve)
        XCTAssertThrowsError(try board.stage("test"))
        XCTAssertEqual(transport.policies, ["allPromised", "allResolved"])
        XCTAssertEqual(board.status["preparationPhase"] as? String, "read_original")
        XCTAssertEqual(board.status["restorePending"] as? Bool, false)
        XCTAssertEqual(board.status["writeUncertain"] as? Bool, false)
        XCTAssertNil(board.status["transactionID"])
        XCTAssertEqual(board.close()["pasteboardRestoreAcknowledged"] as? Bool, true)
        XCTAssertEqual(transport.setCount, 0)
        XCTAssertEqual(transport.items.count, 1)
    }

    func testExplicitFinishIsBoundToLatestTransactionAndPostInputCapture() throws {
        let pasteboardIO = PasteboardIO(), board = NativeTextPasteboard(pasteboardIO: pasteboardIO, policy: .preserve)
        let before = ProcessInfo.processInfo.systemUptime
        try board.stage("ASCII", sourceObservationID: "o1")
        let first = (try XCTUnwrap(board.status["transactionID"] as? String))
        try board.stage("ASCII", sourceObservationID: "o3")
        let latest = (try XCTUnwrap(board.status["transactionID"] as? String))
        XCTAssertNotEqual(first, latest)
        XCTAssertEqual(pasteboardIO.writes, 1)
        XCTAssertEqual(board.status["sourceObservationID"] as? String, "o3")
        XCTAssertEqual(board.preflightStatus?["transactionID"] as? String, latest)
        board.endInputAttempt()
        let after = ProcessInfo.processInfo.systemUptime
        XCTAssertThrowsError(try board.finish(transaction: first, observedAt: after))
        XCTAssertThrowsError(try board.finish(transaction: latest, observedAt: before))
        XCTAssertThrowsError(try board.finish(transaction: latest, observedAt: .nan))
        XCTAssertEqual(pasteboardIO.cleanupWrites, 0)
        XCTAssertEqual(
            try board.finish(transaction: latest, observedAt: after)["pasteboardRestoreAcknowledged"]
                as? Bool, true)
        _ = try board.finish(transaction: latest, observedAt: after)
        _ = board.close()
        XCTAssertEqual(pasteboardIO.cleanupWrites, 1)
        XCTAssertTrue(board.finished)
        XCTAssertEqual(board.status["restorePending"] as? Bool, false)
        XCTAssertNil(board.preflightStatus)
        XCTAssertEqual(board.status["transactionID"] as? String, latest)
        // The next backend transaction uses a fresh manager and fresh backup.
        pasteboardIO.items = [.init(flavors: ["public.text": Data("new original".utf8)])]
        let original = pasteboardIO.items, next = NativeTextPasteboard(pasteboardIO: pasteboardIO, policy: .preserve)
        try next.stage("next")
        XCTAssertThrowsError(
            try next.finish(transaction: latest, observedAt: ProcessInfo.processInfo.systemUptime))
        _ = next.close()
        XCTAssertEqual(pasteboardIO.items, original)
    }

    func testExplicitFinishNeverRetriesFailedRestoreOrOverwritesForeignOwner() throws {
        for foreignWriter in [false, true] {
            let pasteboardIO = PasteboardIO()
            let board = NativeTextPasteboard(pasteboardIO: pasteboardIO, policy: .preserve)
            try board.stage("中文")
            let token = (try XCTUnwrap(board.status["transactionID"] as? String))
            if foreignWriter { pasteboardIO.count += 1 } else { pasteboardIO.failWrite = true }
            let now = ProcessInfo.processInfo.systemUptime
            XCTAssertEqual(
                try board.finish(transaction: token, observedAt: now)["pasteboardRestoreAcknowledged"]
                    as? Bool, false)
            _ = try board.finish(transaction: token, observedAt: now)
            _ = board.close()
            XCTAssertEqual(pasteboardIO.cleanupWrites, foreignWriter ? 0 : 1)
            XCTAssertFalse(board.available)
        }
    }

    func testSETReplyWithoutPayloadUsesPullForVerificationAndClearsExactly() throws {
        let transport = PasteboardTransport(), cancellation = NativeCancellation()
        let pasteboardIO = AppleTextPasteboardIO(transport: transport, cancellation: cancellation)
        let board = NativeTextPasteboard(pasteboardIO: pasteboardIO, policy: .preserve)
        try board.stage("中文，🙂")
        try board.checkOwnership()
        XCTAssertEqual(transport.setCount, 1)
        cancellation.cancel()
        XCTAssertThrowsError(try pasteboardIO.write([], cleanup: false))
        XCTAssertEqual(transport.setCount, 1)
        XCTAssertEqual(board.close()["pasteboardRestoreAcknowledged"] as? Bool, true)
        XCTAssertTrue(transport.items.isEmpty)
        XCTAssertEqual(transport.setCount, 2)
    }
    func testAcknowledgedEmptyWriteWithoutEffectIsNotSuccessfulCleanup() throws {
        let pasteboardIO = PasteboardIO(), board = NativeTextPasteboard(pasteboardIO: pasteboardIO, policy: .preserve)
        try board.stage("中文")
        pasteboardIO.ignoreCleanup = true
        XCTAssertEqual(board.close()["pasteboardRestoreAcknowledged"] as? Bool, false)
        XCTAssertFalse(pasteboardIO.items.isEmpty)
        XCTAssertEqual(pasteboardIO.cleanupWrites, 1)
    }

    func testRemoteSnapshotPreservesTypesOrderRejectsPromisesAndRedactsErrors() throws {
        let items: [[String: Any]] = [
            [
                "types": ["public.text", "public.utf8-plain-text"],
                "data": [
                    "public.text": ["data": Data("中文".utf8)],
                    "public.utf8-plain-text": ["data": Data("中文".utf8)]
                ]
            ]
        ]
        let decoded = try AppleTextPasteboardIO.items(["items": items])
        XCTAssertEqual(decoded[0].types, ["public.text", "public.utf8-plain-text"])
        XCTAssertEqual(decoded[0].flavors["public.text"], Data("中文".utf8))
        XCTAssertTrue(try AppleTextPasteboardIO.items(["items": []]).isEmpty)
        XCTAssertThrowsError(
            try AppleTextPasteboardIO.items([
                "items": [["types": ["public.text"], "data": ["public.text": ["size": 6]]]]
            ]))
        XCTAssertThrowsError(
            try AppleTextPasteboardIO.snapshotReply(
                ["error": "private clipboard text"], command: "PULL_REPLY")
        ) {
            XCTAssertFalse(String(describing: $0).contains("private clipboard text"))
        }
    }
    func testUnicodeRoundTripKeepsPayloadUntilCloseAndRestoresEveryOriginalFlavor() throws {
        let pasteboardIO = PasteboardIO()
        let original = [
            NativeTextPasteboard.Item(flavors: ["public.png": Data([0, 1, 2]), "private.test": Data([255])]),
            NativeTextPasteboard.Item(flavors: ["public.utf8-plain-text": Data("original".utf8)])
        ]
        pasteboardIO.items = original
        let board = NativeTextPasteboard(pasteboardIO: pasteboardIO, policy: .preserve)
        try board.stage("中文 A，🙂")
        XCTAssertEqual(pasteboardIO.items.first?.flavors["public.utf8-plain-text"], Data("中文 A，🙂".utf8))
        try board.checkOwnership()
        try board.stage("中文 A，🙂")
        XCTAssertEqual(pasteboardIO.writes, 1) // Checking a staged payload does not write or paste again.
        try board.stage("下一段")
        XCTAssertEqual(pasteboardIO.writes, 2)
        XCTAssertEqual(board.close()["pasteboardRestoreAcknowledged"] as? Bool, true)
        XCTAssertEqual(pasteboardIO.items, original)
        XCTAssertEqual(pasteboardIO.cleanupWrites, 1)
        _ = board.close()
        XCTAssertEqual(pasteboardIO.writes, 3)
        XCTAssertThrowsError(try board.stage("closed"))
    }

    func testConcurrentWriterIsNotRestoredOverEvenWithIdenticalText() throws {
        let pasteboardIO = PasteboardIO(), board = NativeTextPasteboard(pasteboardIO: pasteboardIO, policy: .preserve)
        try board.stage("中文")
        pasteboardIO.count += 1 // A foreign writer may publish exactly the same bytes.
        XCTAssertThrowsError(try board.checkOwnership())
        XCTAssertThrowsError(try board.stage("中文"))
        let result = board.close()
        XCTAssertEqual(result["pasteboardRestoreAcknowledged"] as? Bool, false)
        XCTAssertEqual(result["pasteboardRestoreSkipped"] as? String, "changed_by_another_client")
        XCTAssertEqual(pasteboardIO.cleanupWrites, 0)
    }

    func testLostWriteReplyDoesNotReplayOrAssumeCleanupOwnership() throws {
        let pasteboardIO = PasteboardIO(), board = NativeTextPasteboard(pasteboardIO: pasteboardIO, policy: .preserve)
        pasteboardIO.failWrite = true
        XCTAssertThrowsError(try board.stage("中文"))
        XCTAssertThrowsError(try board.stage("中文"))
        XCTAssertThrowsError(try board.checkOwnership())
        XCTAssertEqual(pasteboardIO.writes, 1)
        XCTAssertEqual(board.close()["pasteboardRestoreAcknowledged"] as? Bool, false)
        XCTAssertEqual(pasteboardIO.cleanupWrites, 0)
    }

    func testChangedBackupAndChangedPostWriteReadbackRefuseOwnership() throws {
        let pasteboardIO = PasteboardIO(), board = NativeTextPasteboard(pasteboardIO: pasteboardIO, policy: .preserve)
        pasteboardIO.onRead = { pasteboardIO.count += 1 }
        XCTAssertThrowsError(try board.stage("中文"))
        XCTAssertEqual(pasteboardIO.writes, 0)
        XCTAssertEqual(board.close()["pasteboardRestoreAcknowledged"] as? Bool, true)

        let second = PasteboardIO(), secondBoard = NativeTextPasteboard(pasteboardIO: second, policy: .preserve)
        second.onRead = { if second.writes > 0 { second.count += 1 } }
        XCTAssertThrowsError(try secondBoard.stage("中文"))
        XCTAssertEqual(secondBoard.status["writeUncertain"] as? Bool, true)
        XCTAssertEqual(secondBoard.preflightStatus?["writeUncertain"] as? Bool, true)
        XCTAssertEqual(secondBoard.close()["pasteboardRestoreAcknowledged"] as? Bool, false)
        XCTAssertEqual(second.cleanupWrites, 0)
    }

    func testRestoreFailureIsReportedAndNeverRetried() throws {
        let pasteboardIO = PasteboardIO(), board = NativeTextPasteboard(pasteboardIO: pasteboardIO, policy: .preserve)
        try board.stage("中文")
        pasteboardIO.failWrite = true
        XCTAssertEqual(board.close()["pasteboardRestoreAcknowledged"] as? Bool, false)
        _ = board.close()
        XCTAssertEqual(pasteboardIO.cleanupWrites, 1)
    }
}

extension NativeTextPasteboardTests {
    func testDefaultPasteNeverResolvesTheOriginalOrRestoresOnFinishOrClose() throws {
        let transport = PasteboardTransport()
        transport.items = [["types": ["public.text", "public.html"],
                            "data": ["public.text": ["data": Data()], "public.html": ["size": 12]]]]
        let board = NativeTextPasteboard(
            pasteboardIO: AppleTextPasteboardIO(transport: transport, cancellation: NativeCancellation()))
        try board.stage("direct", sourceObservationID: "o1")
        let token = try XCTUnwrap(board.status["transactionID"] as? String)
        XCTAssertEqual(board.status["sourceObservationID"] as? String, "o1")
        XCTAssertEqual(board.status["preparationPhase"] as? String, "ready")
        XCTAssertEqual(board.status["ownershipConfirmed"] as? Bool, true)
        XCTAssertEqual(board.status["writeUncertain"] as? Bool, false)
        XCTAssertEqual(board.status["restorePending"] as? Bool, false)
        XCTAssertEqual(board.status["policy"] as? String, "replace")
        try board.validateForPaste()
        board.endInputAttempt()
        XCTAssertTrue(board.finished)
        XCTAssertNil(board.preflightStatus)
        let result = try board.finish(transaction: token, observedAt: ProcessInfo.processInfo.systemUptime)
        XCTAssertEqual(result["pasteboardRestoreSkipped"] as? String, "not_requested")
        XCTAssertEqual(board.close()["pasteboardRestoreAcknowledged"] as? Bool, true)
        XCTAssertEqual(transport.setCount, 1)
        XCTAssertEqual(transport.policies, ["allPromised", "allPromised", "allResolved", "allPromised",
                                            "allPromised", "allResolved", "allPromised"])
    }

    func testDirectPasteCannotClaimAChangedPayloadOrRepeatAnUncertainWrite() throws {
        for failure in ["write", "read", "replaced"] {
            let clipboard = TouchPasteTestIO()
            clipboard.failWrite = failure == "write"
            clipboard.unresolvedReads = failure == "read" ? 1 : 0
            let board = NativeTextPasteboard(pasteboardIO: clipboard)
            var shortcut = false
            XCTAssertThrowsError(try {
                try board.stage("message")
                clipboard.count += 1
                try board.validateForPaste()
                shortcut = true
            }())
            XCTAssertFalse(shortcut)
            XCTAssertEqual(clipboard.writes, 1)
            if failure != "replaced" {
                XCTAssertTrue(board.status["writeUncertain"] as? Bool == true)
                XCTAssertThrowsError(try board.stage("message"))
            }
            board.endInputAttempt()
            _ = board.close()
            XCTAssertEqual(clipboard.writes, 1)
        }
    }

    func testAnotherClipboardWriterDuringGuardVerificationAndExpiredFinalReadBothPreventWrite() throws {
        let board = PasteboardIO(), clipboard = NativeTextPasteboard(pasteboardIO: board, policy: .preserve)
        let other = [NativeTextPasteboard.Item(flavors: ["public.text": Data("other".utf8)])]
        XCTAssertThrowsError(try clipboard.stage("fixture", beforeWrite: {
            board.items = other
            board.count += 1
        }))
        XCTAssertThrowsError(try clipboard.stage("fixture", checkLifetime: { throw NativeInputFrames.stale }))
        XCTAssertEqual(board.items, other)
        XCTAssertEqual(board.writes, 0)
        XCTAssertFalse(clipboard.hasAttemptedWrite)
        XCTAssertNil(clipboard.status["transactionID"])
    }

    func testPreviewRevocationWhileReadingDoesNotStageOrCreateClipboardOwnership() throws {
        let board = PasteboardIO(), clipboard = NativeTextPasteboard(pasteboardIO: board, policy: .preserve)
        var valid = true
        board.onRead = { valid = false }
        XCTAssertThrowsError(try clipboard.stage("fixture", sourceObservationID: "o1", beforeWrite: {
            if !valid { throw NativeInputFrames.stale }
        }))
        XCTAssertEqual(board.writes, 0)
        XCTAssertFalse(clipboard.hasAttemptedWrite)
        XCTAssertEqual(clipboard.status["restorePending"] as? Bool, false)
        XCTAssertEqual(clipboard.status["writeUncertain"] as? Bool, false)
        XCTAssertNil(clipboard.status["transactionID"])
        XCTAssertNil(clipboard.status["sourceObservationID"])
    }
}

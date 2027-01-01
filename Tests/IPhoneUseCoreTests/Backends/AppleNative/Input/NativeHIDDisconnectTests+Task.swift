import XCTest
@testable import IPhoneUseCore

extension NativeHIDDisconnectTests {
    func testLocalAndDelegatedNavigationOmitPixelsIndependentlyOfRecoveryOwnership() throws {
        for mode in ["owned", "local", "existing", "borrowed", "replaced", "manual", "global", "region"] {
            let initial = mode == "borrowed" || mode == "existing"
            let host = try makeHost(initial: initial)
            var fields: TaskReply = ["taskControlOwner": UUID().uuidString, "includeTaskFrame": true]
            if mode == "local" || mode == "existing" { fields.removeValue(forKey: "taskControlOwner") }
            if !initial {
                XCTAssertEqual(try run(host, "observe", fields: fields)["ok"] as? Bool, true)
            }
            if mode == "replaced" { fields["taskControlOwner"] = UUID().uuidString }
            if mode != "manual" { fields["taskNavigationReceipt"] = true }
            if mode == "global" { fields["maxScreenChange"] = 0.01 }
            if mode == "region" { fields["maxRegionChange"] = 0.0 }
            let tap = try run(host, "tap", fields: fields)
            let facts = try XCTUnwrap(tap["result"] as? TaskReply, mode)
            XCTAssertEqual(facts["transportStatus"] as? String, "sent", mode)
            let direct = mode != "global" && mode != "region"
            XCTAssertEqual(facts["dispatchBasis"] as? String, direct ? "direct" : "requested_comparison", mode)
            XCTAssertEqual(facts["screenGuard"] == nil, direct, mode)
            XCTAssertEqual(facts["preInputCaptures"] as? Int, direct ? 0 : 1, mode)
        }
    }

    func testTicketConsumptionReturnsAProjectionAndScreenshotInOneRequest() throws {
        let host = try makeHost(initial: true)
        let state: TaskReply = ["goal": "Review"]
        let token = try host.observations.checkpoint(state, on: "o1")
        let args: TaskReply = ["reference": "o1", "taskTicket": token,
                               "includeObservation": true, "includeTaskFrame": true]
        let response = try run(host, "batch-inspect", fields: args)
        XCTAssertEqual((response["taskState"] as? TaskReply)?["goal"] as? String, "Review")
        XCTAssertEqual((response["taskFrame"] as? TaskReply)?["observation"] as? String, "o1")
        XCTAssertEqual((response["result"] as? TaskReply)?["observation"] as? String, "o1")
        XCTAssertEqual(try run(host, "batch-inspect", fields: args)["ok"] as? Bool, false)
        XCTAssertTrue(channel.reports.isEmpty)
    }

    func testLockedDisplayCannotReceiveAStandaloneNavigationTap() throws {
        let host = try makeHost(initial: false, locked: true)
        let fields: TaskReply = ["taskControlOwner": UUID().uuidString, "includeTaskFrame": true,
                                 "taskNavigationReceipt": true]
        XCTAssertEqual(try run(host, "observe", fields: fields)["ok"] as? Bool, true)
        let response = try run(host, "tap", fields: fields)
        XCTAssertEqual(response["outcome"] as? String, "not_dispatched")
        XCTAssertTrue(channel.reports.isEmpty)
    }

    private func task(_ fresh: TouchChannel, initial: Bool = false) throws -> (SessionHost, TaskReply) {
        let host = try makeHost(initial: initial) { [channel] in
            if channel.reports.count == 2 { channel.diagnostics = ["errorCode": "native_connection_lost"] }
        }
        let backend = try XCTUnwrap(host.backend as? AppleDeviceBackend)
        let old = try XCTUnwrap(backend.hid)
        old.registeredKeyboard = RegisteredKeyboard(transport: old.transport)
        backend.openTaskHID = { AppleServiceTransport(channel: fresh) }
        let fields: TaskReply = ["taskControlOwner": UUID().uuidString, "includeTaskFrame": true]
        XCTAssertEqual(try run(host, "observe", fields: fields)["ok"] as? Bool, true)
        return (host, fields)
    }

    func testRecoveryAfterReleaseOnlyReadsAndRetiresBothObservations() throws {
        let fresh = TouchChannel()
        let (host, fields) = try task(fresh)
        let tap = try run(host, "tap", fields: fields)
        let facts = try XCTUnwrap(tap["result"] as? TaskReply)
        XCTAssertEqual(tap["outcome"] as? String, "unknown")
        XCTAssertEqual(facts["taskControlLoss"] as? String, "released")
        XCTAssertEqual(facts["afterObservationID"] as? String, "o2")
        var restore = fields
        restore["reference"] = "o2"
        restore["restoreTaskControl"] = try XCTUnwrap(tap["id"])
        let response = try run(host, "observe", fields: restore)
        let result = try XCTUnwrap(response["result"] as? TaskReply)
        let recovery = try XCTUnwrap(result["taskControlRecovery"] as? TaskReply)
        XCTAssertEqual(recovery["inputReportsSent"] as? Int, 0)
        XCTAssertEqual(result["observation"] as? String, "o3")
        XCTAssertEqual(host.observations.currentID, "o3")
        XCTAssertEqual(try run(host, "observe", fields: restore)["ok"] as? Bool, false)
        XCTAssertEqual(try run(host, "tap", fields: fields)["outcome"] as? String, "not_dispatched")
        XCTAssertEqual(fresh.requests, 1)
        XCTAssertTrue(fresh.reports.isEmpty)
        XCTAssertEqual(channel.reports.map { $0[3] }, [0xc2, 2])
    }

    func testRecoveryAfterInventoryLossUsesLastNegotiatedSurface() throws {
        let fresh = TouchChannel()
        let (host, fields) = try task(fresh)
        channel.failLookup = true
        let tap = try run(host, "tap", fields: fields)
        let facts = try XCTUnwrap(tap["result"] as? TaskReply)
        XCTAssertEqual(facts["taskControlLoss"] as? String, "refused")
        var restore = fields
        restore["reference"] = "o1"
        restore["restoreTaskControl"] = try XCTUnwrap(tap["id"])
        let reply = try run(host, "observe", fields: restore)
        XCTAssertEqual((reply["result"] as? TaskReply)?["observation"] as? String, "o2")
        XCTAssertEqual(fresh.requests, 1)
        XCTAssertTrue(fresh.reports.isEmpty && channel.reports.isEmpty)
    }

    func testBorrowedTaskCannotClaimControlRecovery() throws {
        let fresh = TouchChannel()
        let (host, fields) = try task(fresh, initial: true)
        channel.diagnostics = ["errorCode": "native_connection_lost"]
        let observation = try run(host, "observe", fields: fields)
        let result = try XCTUnwrap(observation["result"] as? TaskReply)
        XCTAssertNil(result["taskControlLoss"])
        var restore = fields
        restore["reference"] = result["observation"]
        restore["restoreTaskControl"] = observation["id"]
        XCTAssertEqual(try run(host, "observe", fields: restore)["ok"] as? Bool, false)
        XCTAssertEqual(fresh.requests, 0)
    }

    func testChangingOwnerRevokesRecoveryEvenIfReferenceMatches() throws {
        let fresh = TouchChannel()
        let (host, fields) = try task(fresh)
        channel.diagnostics = ["errorCode": "native_connection_lost"]
        let observation = try run(host, "observe", fields: fields)
        let result = try XCTUnwrap(observation["result"] as? TaskReply)
        XCTAssertEqual(result["taskControlLoss"] as? String, "observed")
        var restore = fields
        restore["reference"] = result["observation"]
        restore["restoreTaskControl"] = observation["id"]
        var other = restore
        other["taskControlOwner"] = UUID().uuidString
        for request in [other, restore] {
            XCTAssertEqual(try run(host, "observe", fields: request)["ok"] as? Bool, false)
        }
        host.observations.invalidate("display_changed")
        let again = try run(host, "observe", fields: fields)
        XCTAssertNil((again["result"] as? TaskReply)?["taskControlLoss"])
        XCTAssertEqual(fresh.requests, 0)
    }

    func testUncertainReleaseNeverOffersRecovery() throws {
        let fresh = TouchChannel()
        let (host, fields) = try task(fresh)
        channel.failRelease = true
        let reply = try run(host, "tap", fields: fields)
        let result = try XCTUnwrap(reply["result"] as? TaskReply)
        XCTAssertNil(result["taskControlLoss"])
        XCTAssertEqual(result["controlErrorCode"] as? String, "native_release_uncertain")
        XCTAssertEqual(fresh.requests, 0)
    }
}

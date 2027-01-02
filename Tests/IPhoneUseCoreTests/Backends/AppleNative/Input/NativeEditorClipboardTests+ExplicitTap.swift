import XCTest
@testable import IPhoneUseCore

extension NativeEditorClipboardTests {
    private func buttonHost(_ clipboard: TouchPasteTestIO, _ transport: KeyboardTransport) throws -> SessionHost {
        let reader = try editorWorker(keyboard: """
            value.pop('textResponder')
            children[1]['attributes'].update({'5004':'UIButton', '2004':1, '2001':'Action'})
            """)
        return try makeHost(reader, clipboard: clipboard, transport: transport)
    }

    func testStandardKeyboardCommandsHaveNoElementAddressAtTheHostBoundary() throws {
        let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
        let host = try buttonHost(clipboard, transport)
        let capture = try host.backend.observe()
        XCTAssertEqual(capture.nodes[2].role, "button")
        let ref = try XCTUnwrap(host.observations.store(capture)["observation"] as? String)
        for operation in ["type", "press"] {
            var payload: TaskReply = [
                "id": UUID().uuidString, "session": host.config.session, "version": 2,
                "op": operation, "reference": ref + ":e3"
            ]
            if operation == "type" {
                payload["text"] = "x"
                payload["mode"] = "insert"
            } else {
                payload["key"] = "return"
            }
            let request = HostRequest(payload, config: host.config) { reply, _ in
                XCTAssertEqual(reply["outcome"] as? String, "not_dispatched")
            }
            XCTAssertFalse(request.validate())
            XCTAssertEqual(request.rejectionCode, "invalid_reference")
            XCTAssertNil(request.action)
        }
        XCTAssertTrue(transport.destinations.isEmpty)
        XCTAssertEqual(host.observations.currentID, ref)
        _ = try tap(host, ref + ":e3")
        XCTAssertEqual(transport.destinations, [987, 987])
        XCTAssertEqual(clipboard.writes, 0)
    }

    func testKeyboardEditsNeverTouchAnApplicationControlEvenWithMissingFocus() throws {
        let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
        let host = try buttonHost(clipboard, transport)
        let capture = try host.backend.observe()
        XCTAssertNil(AXNode.keyboardFocus(in: capture.nodes))
        var ref = try XCTUnwrap(host.observations.store(capture)["observation"] as? String)
        for mode in ["replace", "append", "insert"] {
            let reply = try issue(host, "type", ["reference": ref, "mode": mode, "text": "x"])
            let facts = try XCTUnwrap(reply["result"] as? TaskReply)
            XCTAssertEqual(facts["charactersQueued"] as? Int, 1)
            XCTAssertEqual(facts["keyboardReleaseQueued"] as? Bool, true)
            ref = try XCTUnwrap(facts["afterObservationID"] as? String)
        }
        let press = try issue(host, "press", ["reference": ref, "key": "return"])
        XCTAssertEqual((press["result"] as? TaskReply)?["keyboardReleaseQueued"] as? Bool, true)
        XCTAssertEqual(Set(transport.destinations), [761])
        XCTAssertEqual(clipboard.writes, 0)
    }

    func testDelegateReviewSendsLiteralEditAndReturnWithoutAXEditorOrFocus() throws {
        let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
        let reader = try editorWorker(keyboard: """
            value.pop('textResponder')
            for child in children[:2]:
                child['attributes'].update({'5004':'UILabel', '2004':0})
            """)
        let host = try makeHost(reader, clipboard: clipboard, transport: transport)
        let capture = try host.backend.observe()
        XCTAssertNil(AXNode.keyboardFocus(in: capture.nodes))
        XCTAssertFalse(capture.nodes.contains { ["text_field", "text_view", "search_field"].contains($0.role) })
        let ref = try XCTUnwrap(host.observations.store(capture)["observation"] as? String)
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Search for x"])
        let planner = TaskPlannerStub()
        planner.decisions = [
            try TaskReview.decode("""
                {"outcome":"act","replace":"all","sources":[],"note":"","steps":[
                  {"op":"type","text":"x","values":{"mode":"insert"}},
                  {"op":"press","text":null,"values":{"key":"return"}}]}
                """, delivered: []),
            TaskDecision(steps: [], note: "Inspect results", outcome: .answer)
        ]
        var calls: [String] = []
        let run = TaskExecution(session: host.config.session, plan: controller.plan, planner: planner) { action, args in
            calls.append(action)
            return try self.issue(host, action, args)
        }
        run.controller = controller
        let result = run.run(reference: ref)
        XCTAssertEqual(result["ok"] as? Bool, true, String(describing: result["error"]))
        XCTAssertEqual(calls, ["batch-inspect", "type", "press"])
        XCTAssertEqual(planner.contexts.count, 2)
        XCTAssertEqual(Set(transport.destinations), [761])
        XCTAssertEqual(clipboard.writes, 0)
        XCTAssertEqual(run.trace.compactMap { $0["keyboardReleaseQueued"] as? Bool }, [true, true])
        XCTAssertEqual(run.trace.first?["charactersQueued"] as? Int, 1)
        XCTAssertEqual(run.trace.first?["afterObservationID"] as? String,
                       run.trace.last?["sourceObservationID"] as? String)
        XCTAssertEqual(run.attempts.compactMap { $0["sent"] as? Int }, [1, 1])
    }

    func testExplicitTapAndTypeSendOneContactAndOneKeyInOrderWithoutFocusEcho() throws {
        let clipboard = TouchPasteTestIO(), transport = KeyboardTransport()
        let host = try buttonHost(clipboard, transport)
        let ref = try XCTUnwrap(host.observations.store(host.backend.observe())["observation"] as? String)
        var calls: [String] = []
        let run = BatchExecution(session: host.config.session) { operation, fields in
            calls.append(operation)
            let reply = try self.issue(host, operation, fields)
            if operation == "tap" {
                let frame = try XCTUnwrap(reply["batchFrame"] as? TaskReply)
                XCTAssertEqual((frame["elements"] as? [TaskReply])?.count, 0)
            }
            return reply
        }
        let plan = try BatchPlan(Data(#"[{"op":"tap","target":"e3"},{"op":"type","text":"x"}]"#.utf8))
        let result = run.run(plan, reference: ref)
        XCTAssertEqual(calls, ["batch-inspect", "tap", "type"])
        XCTAssertEqual(result["completed"] as? Int, 2)
        let steps = try XCTUnwrap(result["steps"] as? [TaskReply])
        XCTAssertEqual(steps.compactMap { $0["op"] as? String }, ["tap", "type"])
        XCTAssertEqual(steps.compactMap { $0["outcome"] as? String }, ["unknown", "unknown"])
        XCTAssertEqual(steps.first?["contactReleaseQueued"] as? Bool, true)
        XCTAssertEqual(steps.last?["keyboardReleaseQueued"] as? Bool, true)
        XCTAssertEqual(steps.last?["charactersQueued"] as? Int, 1)
        XCTAssertEqual(transport.destinations, [987, 987, 761, 761])
        XCTAssertEqual(clipboard.writes, 0)
    }
}

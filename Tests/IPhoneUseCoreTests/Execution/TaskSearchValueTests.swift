import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskSearchValueTests: XCTestCase {
    private let rect = CGRect(x: 56, y: 62, width: 205, height: 24)
    private let screen = CGRect(x: 0, y: 0, width: 390, height: 844)

    private func node(_ index: Int, role: String, title: String, rect: CGRect, extra: TaskReply = [:]) -> AXNode {
        var data: TaskReply = [
            "attributeSource": "axp-native-snapshot", "label": title, "enabled": true,
            "nativeElement": ["pid": 100, "objectID": String(91 + index)] as TaskReply,
            "frame": ["x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height]
        ]
        data.merge(extra) { _, newer in newer }
        return AXNode(index: index, parent: 0, role: role, attributes: data)
    }

    private func toolbar(value: String? = nil, key: String = "Search") -> [AXNode] {
        var data: TaskReply = ["keyboardFocus": true, "textState": "unknown"]
        var attributes: TaskReply = ["2004": 0]
        attributes["2006"] = value
        data["nativeAttributes"] = attributes
        data["value"] = value
        let editor = node(1, role: "text_view", title: "", rect: rect, extra: data)
        let submit = node(2, role: "button", title: "Search", rect: CGRect(x: 303, y: 62, width: 61, height: 24))
        let search = node(3, role: "key", title: key, rect: CGRect(x: 275, y: 680, width: 92, height: 46),
                          extra: ["visible": true])
        let placeholder = node(4, role: "text", title: "Type here", rect: rect)
        return [editor, submit, search] + (value == nil ? [placeholder] : [])
    }

    func testCustomEditorRequiresAUniqueResponderAndMatchingPlaceholderOrValue() throws {
        let rows = toolbar()
        let hint = try XCTUnwrap(TaskSearchAccessory.project(rows, screen: screen))
        XCTAssertEqual(hint.responder?.value, "")
        XCTAssertNil(TaskSearchAccessory.project(toolbar(key: "Send"), screen: screen))
        XCTAssertNil(TaskSearchAccessory.project(rows + [rows[0]], screen: screen))
        XCTAssertNil(TaskSearchAccessory.project(Array(rows.dropLast()), screen: screen)?.responder)
        let copy = node(5, role: "static_text", title: "Type here", rect: rect)
        let conflict = node(6, role: "static_text", title: "Other", rect: rect)
        XCTAssertEqual(TaskSearchAccessory.project(rows + [copy], screen: screen)?.responder?.value, "")
        XCTAssertNil(TaskSearchAccessory.project(rows + [conflict], screen: screen)?.responder)
        XCTAssertEqual(TaskSearchAccessory.project(toolbar(value: "Hill"), screen: screen)?.responder?.value, "Hill")
        let invalid = node(1, role: "text_view", title: "", rect: rect, extra: [
            "keyboardFocus": true, "value": "Hill", "nativeAttributes": ["2006": "Valley"]
        ])
        XCTAssertNil(TaskSearchValue.current(invalid, in: [invalid]))
    }

    func testToolbarHintsAreNotPreconditionsForText() throws {
        let valid: TaskReply = ["reference": "o1", "includeTaskFrame": true, "text": "Hill",
                                "toolbarSearchText": "", "mode": "insert"]
        XCTAssertNoThrow(try DeviceAction(operation: "type", request: valid, allowScreenText: true))
        let changes: [TaskReply] = [
            ["mode": "replace"], ["toolbarSearchText": "Other"], ["includeTaskFrame": false],
            ["reference": "o1:e2"], ["fieldRect": "4,6,100,60"], ["text": "a\nb"], ["expectedText": ""]
        ]
        for change in changes {
            let request = valid.merging(change) { _, newer in newer }
            let action = try DeviceAction(operation: "type", request: request, allowScreenText: true)
            XCTAssertEqual(action.fields["mode"] as? String, request["mode"] as? String)
            XCTAssertEqual(action.fields["text"] as? String, request["text"] as? String)
        }
        XCTAssertThrowsError(try DeviceAction(operation: "type", request: valid, allowScreenText: false))
    }

    func testCustomSearchUsesOneBoundEditThenACorroboratedControl() throws {
        let host = try TaskHarness()
        let search = TaskHarness.row("Search", 660, role: "key", ref: "e4")
        let title = TaskLine(text: "Search", box: CGRect(x: 302, y: 63, width: 48, height: 20))
        var editor = host.frame(1, [search], lines: [title])
        editor.searchHint = TaskSearchAccessory.project(toolbar(), screen: screen)
        var typed = host.frame(2, [search], lines: [title])
        typed.searchHint = TaskSearchAccessory.project(toolbar(value: "Hill"), screen: screen)
        let result = host.frame(3, [TaskHarness.row("Hill", 56, role: "search_field", value: "Hill")])
        host.replies = try [host.reply(editor), host.reply(typed, source: "o1"), host.reply(result, source: "o2")]
        let plan = try TaskController(entry: .local, fields: ["goal": "Look up Hill", "queries": ["Hill"]])
        let response = try host.continuous(plan)
        XCTAssertEqual(response["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "tap"])
        XCTAssertEqual(host.fields[1]["toolbarSearchText"] as? String, "")
        XCTAssertEqual(host.fields[1]["reference"] as? String, "o1")
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
    }

    func testLensNeedsRingAndHandleAndCannotSelectAnUnrelatedIcon() {
        var ring = [CGPoint]()
        for row in 0...20 {
            for column in 0...20 {
                let radius = hypot(CGFloat(column - 8), CGFloat(row - 8))
                if abs(radius - 7.5) < 1 { ring.append(CGPoint(x: column, y: row)) }
            }
        }
        let handle = (14...20).map { CGPoint(x: $0, y: $0) }
        XCTAssertFalse(TaskSearchIcon.lens(ring))
        XCTAssertTrue(TaskSearchIcon.lens(ring + handle))
        XCTAssertFalse(TaskSearchIcon.lens(ring + handle + [CGPoint(x: 8, y: 8)]))
    }

    func testSingleUseHandoffCanNeverSurviveALaterObservation() throws {
        let host = try TaskHarness()
        let cache = ObservationCache(directory: host.folder)
        let frame = CapturedObservation(nodes: [], metadata: [:], screenshot: Data([0]))
        _ = try cache.store(frame)
        let ticket = try cache.checkpoint(["goal": "Read"], on: "o1")
        XCTAssertThrowsError(try cache.resume(UUID().uuidString, on: "o1"))
        XCTAssertEqual(try cache.resume(ticket, on: "o1")["goal"] as? String, "Read")
        XCTAssertThrowsError(try cache.resume(ticket, on: "o1"))
        let old = try cache.checkpoint(["goal": "Another"], on: "o1")
        _ = try cache.store(frame)
        XCTAssertThrowsError(try cache.resume(old, on: "o1"))
        XCTAssertThrowsError(try cache.resume(old, on: "o2"))
    }

    func testExactResponderCorroboratesMissingTextButNotAConflictingField() throws {
        let host = try TaskHarness()
        let hint = try XCTUnwrap(TaskSearchAccessory.project(toolbar(value: "Oak"), screen: screen))
        let search = TaskLine(text: "Search", box: CGRect(x: 303, y: 62, width: 61, height: 24), confidence: 0.5)
        let other = TaskLine(text: "Elm", box: rect)
        let send = TaskLine(text: "Send", box: search.box)
        for (index, lines) in [[search], [search, other], [send], [], [search], [search, search]].enumerated() {
            let key = TaskHarness.row("a", 520, role: "key")
            var frame = host.frame(index + 1, [key], lines: lines)
            frame.searchHint = hint
            frame.partial = index == 4
            let file = host.folder.appendingPathComponent(frame.observation)
            let page = TaskPage(frame, result: ["screenshot": file.path]) { data, _ in
                try XCTUnwrap(host.images[data])
            }
            XCTAssertEqual(try page.ownsSearchValue("Oak", hint: hint), index == 0)
            XCTAssertFalse(try page.ownsSearchValue("Elm", hint: hint))
        }
    }

    func testMissingKeyboardActionCanOnlyCorroborateAVisibleSuggestion() throws {
        let host = try TaskHarness()
        let target = CGRect(x: 82, y: 200, width: 60, height: 20)
        var rows = toolbar(key: "a")
        for index in 5...6 {
            rows.append(node(index, role: "key", title: "a", rect: CGRect(
                x: 40 * CGFloat(index), y: 520, width: 20, height: 40), extra: ["visible": true]))
        }
        rows.append(node(7, role: "text", title: "Hill", rect: target, extra: ["externalProcessReference": false]))
        XCTAssertNil(TaskSearchAccessory.project(rows, screen: screen))
        let hint = try XCTUnwrap(TaskSearchAccessory.project(rows, screen: screen, allowSuggestions: true))
        XCTAssertNotNil(hint.suggestions)
        let editor = try XCTUnwrap(hint.responder)
        let query = try TaskStep(["op": "query", "text": "Hill", "submit": true])
        let button = TaskLine(text: "Search", box: CGRect(x: 306, y: 64, width: 44, height: 18))
        let word = TaskLine(text: "Hill", box: target)
        let second = TaskLine(text: "Hill", box: target.offsetBy(dx: 0, dy: 50))
        let variants = [[button, word], [button], [word], [button, word, second], [button, second],
                        [button, word, second]]
        for (index, lines) in variants.enumerated() {
            let key = TaskHarness.row("a", 520, role: "key")
            var frame = host.frame(index + 1, [key], lines: lines)
            frame.searchHint = hint
            if index == 5 {
                frame.searchHint?.suggestions?.append(TaskSuggestion(text: "Hill", box: ScreenRect(second.box)))
            }
            let file = host.folder.appendingPathComponent(frame.observation)
            let page = TaskPage(frame, result: ["screenshot": file.path]) { data, _ in
                try XCTUnwrap(host.images[data])
            }
            XCTAssertFalse(page.canEditSearch(editor))
            XCTAssertEqual(try page.suggestion(query)?.source, [0, 3].contains(index) ? "ocr_suggestion" : nil)
            let plan = try TaskController(entry: .delegated, fields: ["goal": "Find Hill"])
            plan.criteria.literalInput = true
            plan.rememberSuggestions(on: page, remaining: [query])
            XCTAssertTrue(plan.suggestedQueries.isEmpty)
            plan.criteria.literalInput = false
            plan.rememberSuggestions(on: page, remaining: [query])
            XCTAssertEqual(plan.suggestedQueries.contains("Hill"), [0, 3].contains(index))
        }
    }

    func testVisibleToolbarAndSuggestionNeedNoOCRorAgreementFromUnlocatedAliases() throws {
        let host = try TaskHarness()
        var hint = try XCTUnwrap(TaskSearchAccessory.project(toolbar(), screen: screen))
        let button = TaskElement(ref: "e2", role: "button", label: "Search", rect: try XCTUnwrap(hint.submit))
        let row = TaskElement(ref: "e3", role: "text", label: "Hill",
                              rect: ScreenRect(CGRect(x: 82, y: 200, width: 60, height: 20)))
        let other = ScreenRect(row.box.offsetBy(dx: 0, dy: 50))
        hint.suggestions = [TaskSuggestion(text: "Hill", box: row.rect), TaskSuggestion(text: "Hill", box: other)]
        let key = TaskHarness.row("a", 520, role: "key", ref: "e4")
        var frame = host.frame(1, [button, row, key])
        frame.searchHint = hint
        let page = TaskPage(frame, result: [:])
        let query = try TaskStep(["op": "query", "text": "Hill", "submit": true])
        let target = try XCTUnwrap(page.suggestion(query))
        XCTAssertEqual(target.source, "ax_suggestion")
        XCTAssertEqual(target.point, row.center)
    }

    func indirect(value: String? = nil, action: String = "Search", keys: Bool = true) -> [AXNode] {
        var rows = toolbar(value: value).filter { $0.role != "key" }
        if !keys { return rows }
        rows += (5...7).map { index in
            node(index, role: "key", title: "x", rect: CGRect(x: 30 * index, y: 660, width: 25, height: 40),
                 extra: ["visible": true])
        }
        rows.append(node(8, role: "key", title: action, rect: CGRect(x: 280, y: 660, width: 80, height: 40),
                         extra: ["visible": false]))
        return rows
    }

    func testKeyboardCueNeedsIndependentToolbarAndMatchingPixels() throws {
        let host = try TaskHarness()
        let rows = indirect()
        let hint = try XCTUnwrap(TaskSearchAccessory.project(rows, screen: screen, allowSuggestions: true))
        let editor = try XCTUnwrap(hint.responder)
        XCTAssertEqual(hint.toolbar, .visual)
        XCTAssertNil(TaskSearchAccessory.project(rows, screen: screen))
        let send = try XCTUnwrap(indirect(action: "Send").last)
        let secure = node(1, role: "text_view", title: "", rect: rect, extra: [
            "keyboardFocus": true, "textState": "unknown", "nativeAttributes": ["2004": 0x1000000]
        ])
        for conflict in [rows + [send], indirect(action: "Done"), [secure] + rows.dropFirst()] {
            XCTAssertNil(TaskSearchAccessory.project(conflict, screen: screen, allowSuggestions: true)?.toolbar)
        }
        for (index, title) in ["Search", "Send"].enumerated() {
            let line = TaskLine(text: title, box: CGRect(x: 308, y: 63, width: 42, height: 17))
            var frame = host.frame(index + 1, lines: [line])
            frame.searchHint = hint
            frame.keyboard = true
            let result = try XCTUnwrap(host.reply(frame)["result"] as? TaskReply)
            let page = TaskPage(frame, result: result) { data, _ in try XCTUnwrap(host.images[data]) }
            XCTAssertEqual(page.canEditSearch(editor), index == 0)
        }
    }

    func testFirstEditLosingKeyboardBindsTheSameEditorAndTapsFreshButtonOnce() throws {
        let host = try TaskHarness(), planner = TaskPlannerStub()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Find maple"])
        controller.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["queries": ["maple"]]) })
        let line = TaskLine(text: "Search", box: CGRect(x: 308, y: 63, width: 42, height: 17))
        var blank = host.frame(1, lines: [line])
        blank.searchHint = TaskSearchAccessory.project(indirect(), screen: screen, allowSuggestions: true)
        blank.keyboard = true
        blank.axLease = "one"
        var edited = host.frame(2, lines: [line])
        edited.axLease = "one"
        edited.searchEcho = TaskSearchAccessory.project(indirect(value: "maple", keys: false), screen: screen,
                                                        allowSuggestions: true)
        let result = host.frame(3, [TaskHarness.row("Search", 65, role: "search_field", value: "maple"),
                                    TaskHarness.row("A maple tree", 200, ref: "e2")])
        host.replies = try [host.reply(blank), host.reply(edited, source: "o1"), host.reply(result, source: "o2")]
        planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer)]
        let response = try host.continuous(controller, planner: planner)
        XCTAssertEqual(response["ok"] as? Bool, true)
        XCTAssertEqual(host.calls, ["batch-inspect", "type", "tap"])
        XCTAssertEqual(host.fields.dropFirst().first?["toolbarSearchText"] as? String, "")
        XCTAssertEqual(host.fields.dropFirst().first?["taskSearchEdit"] as? Bool, true)
        XCTAssertEqual(host.fields.last?["reference"] as? String, "o2")
        let original = TaskPage(blank, result: [:])
        let item = try XCTUnwrap(blank.searchHint?.responder)
        edited.axLease = "new"
        let other = TaskPage(edited, result: [:])
        let proof = TaskSearchEdit(source: original, field: item, before: "", text: "maple")
        XCTAssertNil(proof.echo(on: other))
        XCTAssertNil(other.confirmedEcho)
    }
}

extension TaskSearchValueTests {
    func testOwnedToolbarPasteSurvivesAXChangeAtEitherReceiptWithoutReplaying() throws {
        for mode in ["typed", "restored", "both", "foreign", "send", "changed"] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let control = try TaskController(entry: .delegated, fields: ["goal": "Find maple"])
            control.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["queries": ["maple"]]) })
            host.replies = try toolbarPaste(host, mode: mode)
            let accepted = ["typed", "restored", "both"].contains(mode)
            planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: accepted ? .answer : .blocked)]
            let reply = try host.continuous(control, planner: planner)
            XCTAssertEqual(reply["ok"] as? Bool, accepted, mode)
            XCTAssertEqual(reply["inputUnresolved"] as? Bool, false, mode)
            XCTAssertEqual(host.calls, ["batch-inspect", "type", "text-finish"] + (accepted ? ["tap"] : []), mode)
            if accepted { XCTAssertEqual(host.fields.last?["reference"] as? String, "o3", mode) }
        }
    }

    private func toolbarPaste(_ host: TaskHarness, mode: String) throws -> [TaskReply] {
        let box = CGRect(x: 308, y: 63, width: 42, height: 17)
        let line = TaskLine(text: "Search", box: box)
        var blank = host.frame(1, lines: [line])
        blank.searchHint = TaskSearchAccessory.project(indirect(), screen: screen, allowSuggestions: true)
        blank.keyboard = true
        blank.stable = false
        blank.axLease = "one"
        var typed = host.frame(2, lines: [line])
        typed.axLease = ["typed", "both"].contains(mode) ? "two" : "one"
        let rows = indirect(value: "maple", keys: false)
        typed.searchEcho = TaskSearchAccessory.project(rows, screen: screen, allowSuggestions: true)
        let caption = TaskLine(text: mode == "send" ? "Send" : "Search", box: box)
        var last = host.frame(3, lines: [caption])
        last.axLease = mode == "typed" ? "two" : "three"
        last.searchEcho = typed.searchEcho
        if mode == "foreign" { last.searchEcho?.responder?.identity = "other" }
        if mode == "changed" { last.searchEcho?.responder?.value = "elm" }
        let board: TaskReply = ["restorePending": true, "writeUncertain": false, "sourceObservationID": "o1",
                                "transactionID": UUID().uuidString, "ownershipConfirmed": true]
        let facts: TaskReply = ["pasteboard": board, "keyboardReleaseQueued": true, "pasteShortcutQueued": true]
        var ack = try host.reply(last, source: "o2", facts: ["pasteboardRestoreAcknowledged": true])
        ack["ok"] = true
        ack["outcome"] = "completed"
        ack["error"] = nil
        let result = host.frame(4, [TaskHarness.row("Search", 65, role: "search_field", value: "maple"),
                                    TaskHarness.row("A maple tree", 200, ref: "e2")])
        return try [host.reply(blank), host.reply(typed, source: "o1", facts: facts), ack,
                    host.reply(result, source: "o3")]
    }
}

extension TaskSearchValueTests {
    func testHiddenKeyboardRefinementRequiresFreshOwnQuery() throws {
        for mode in ["same", "changed", "replaced", "reconnected", "different", "expanded"] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let controller = try TaskController(entry: .delegated, fields: ["goal": "Look up oak then red oak"])
            let reconnect = mode == "reconnected" || mode == "different"
            controller.standalone = reconnect
            controller.routeReady = PreparedRoute(stop: {}, prepare: { try TaskRoute(["queries": ["oak", "red oak"]]) })
            let line = TaskLine(text: "Search", box: CGRect(x: 308, y: 63, width: 42, height: 17))
            func keyboard(_ index: Int, value: String?) -> TaskFrame {
                var frame = host.frame(index, lines: [line])
                let rows = indirect(value: value, keys: index == 1)
                let hint = TaskSearchAccessory.project(rows, screen: screen, allowSuggestions: true)
                frame.keyboard = index == 1
                if frame.keyboard { frame.searchHint = hint } else { frame.searchEcho = hint }
                frame.axLease = index >= 4 && mode == "replaced" ? "other" : "lease"
                return frame
            }
            func results(_ index: Int, _ value: String) -> TaskFrame {
                let unfocused = mode == "expanded" ? rect.insetBy(dx: 18, dy: 0) : rect
                let field = TaskElement(ref: "e1", role: "text_view", label: "", rect: ScreenRect(unfocused),
                                        value: value, state: "nonempty", identity: "visible")
                let button = TaskElement(ref: "e2", role: "button", label: "Search", rect: ScreenRect(line.box))
                var frame = host.frame(index, [field, button, TaskHarness.row("Tree", 132, ref: "e3")], lines: [line])
                frame.partial = mode == "expanded"
                frame.axLease = "lease"
                return frame
            }
            host.replies = try [
                host.reply(keyboard(1, value: nil)), host.reply(keyboard(2, value: "oak"), source: "o1"),
                host.reply(results(3, "oak"), source: "o2"),
                host.reply(keyboard(4, value: mode == "changed" ? "other" : "oak"), source: reconnect ? "o7" : "o3"),
                host.reply(keyboard(5, value: "red oak"), source: "o4"), host.reply(results(6, "red oak"), source: "o5")
            ]
            if reconnect {
                try interruptToolbar(host, next: results(7, mode == "different" ? "elm" : "oak"))
            }
            let success = ["same", "reconnected", "replaced", "expanded"].contains(mode)
            let outcome: TaskReview.Outcome = success ? .answer : .blocked
            planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: outcome)]
            let response = try host.continuous(controller, planner: planner)
            try checkToolbar(host, mode: mode, success: success, response: response)
        }
    }

    private func interruptToolbar(_ host: TaskHarness, next: TaskFrame) throws {
        let failure: TaskReply = [
            "id": "lost", "session": "example", "ok": false, "outcome": "not_dispatched",
            "error": ["code": "native_control_unavailable"],
            "result": ["controlAvailable": false, "sessionClosing": false, "hidState": "disconnected",
                       "controlErrorCode": "native_hid_disconnected", "taskControlLoss": "refused"] as TaskReply
        ]
        var fresh = try host.reply(next)
        fresh["session"] = "example"
        var facts = try XCTUnwrap(fresh["result"] as? TaskReply)
        facts["taskControlRecovery"] = ["interruptedRequest": "lost", "replaced": true,
                                        "surfaceMatched": true, "inputReportsSent": 0] as TaskReply
        fresh["result"] = facts
        host.replies.insert(contentsOf: [failure, fresh], at: 3)
    }

    private func checkToolbar(_ host: TaskHarness, mode: String, success: Bool, response: TaskReply) throws {
        XCTAssertEqual(host.calls.filter { $0 == "type" }.count, success ? 2 : 1)
        if mode == "different" { XCTAssertEqual(host.calls.filter { $0 == "tap" }.count, 2) }
        guard success else {
            XCTAssertEqual(response["ok"] as? Bool, false)
            return
        }
        XCTAssertEqual(response["ok"] as? Bool, true)
        if mode == "reconnected" {
            XCTAssertEqual(host.calls, ["batch-inspect", "type", "tap", "tap", "observe", "tap", "type", "tap"])
            XCTAssertEqual(host.fields.dropFirst(5).first?["reference"] as? String, "o7")
        } else {
            XCTAssertEqual(host.calls, ["batch-inspect", "type", "tap", "tap", "type", "tap"])
        }
        let replacement = try XCTUnwrap(host.fields.first { $0["taskSearchRefinement"] as? Bool == true })
        XCTAssertEqual(replacement["reference"] as? String, "o4")
        XCTAssertEqual(replacement["mode"] as? String, "replace")
        XCTAssertEqual(replacement["toolbarSearchText"] as? String, "oak")
    }
}

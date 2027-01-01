import XCTest
@testable import IPhoneUseCore

final class NativeKeyboardSessionTests: XCTestCase {
    func testOnlyColdUnprefixedAutoPasteUsesAnAvailableAlternateThenRestores() throws {
        for start: KeyboardSource in [.pinyin, .latin] {
            for mode in ["insert", "replace", "append"] {
                for unused in [false, true] {
                    var active = start
                    var switches = [KeyboardSource]()
                    let session = NativeKeyboardSession(
                        initial: .init(source: start, multiline: false), menu: { nil },
                        observe: { .init(source: active, multiline: false) }, select: { _, choose in
                            active = choose([.pinyin, .latin, .emoji])
                            switches.append(active)
                            return active
                        }, exitEmoji: { XCTFail("No emoji panel") })
                    let request = TextInputPlanner(text: "👩🏿‍🔬", mode: mode, canInsert: false, canSetValue: false)
                    guard case .paste = try session.resolve(request, unusedRegistration: unused) else {
                        return XCTFail("Unexpected method")
                    }
                    let expected = unused && mode == "insert"
                    let other: KeyboardSource = start == .pinyin ? .latin : .pinyin
                    XCTAssertEqual(active, expected ? other : start)
                    let result = session.finish(canSend: true)
                    XCTAssertEqual(switches, expected ? [other, start] : [])
                    XCTAssertEqual(result["sourceRestoration"] as? String, expected ? "observed" : nil)
                    XCTAssertEqual(active, start)
                }
            }
        }
    }

    func testColdRegistrationDoesNotForceAnUnavailableLayoutOrReplaceKeys() throws {
        var sources = [KeyboardSource]()
        let session = NativeKeyboardSession(
            initial: .init(source: .latin, multiline: false), menu: { nil },
            observe: { .init(source: .latin, multiline: false) }, select: { _, choose in
                let active = choose([.latin, .emoji, .other("Français")])
                sources.append(active)
                return active
            }, exitEmoji: {})
        let english = TextInputPlanner(text: "ab", mode: "insert", canInsert: false, canSetValue: false)
        guard case .keyboard = try session.resolve(english, unusedRegistration: true) else {
            return XCTFail("An active encoder should type directly")
        }
        XCTAssertTrue(sources.isEmpty)
        let unicode = TextInputPlanner(text: "日本語です", mode: "insert", canInsert: false, canSetValue: false)
        guard case .paste = try session.resolve(unicode, unusedRegistration: true) else {
            return XCTFail("An alternate keyboard is optional for paste")
        }
        _ = session.finish(canSend: true)
        XCTAssertEqual(sources, [.latin])
    }
}

// MARK: - Held input source picker

extension NativeKeyboardSessionTests {
    private func switcherRows() -> [AXNode] {
        func row(_ label: String, centerY: Double, selected: Bool = false, parent: Int = 0) -> AXNode {
            let attrs: [String: Any] = ["5003": "UITableViewCellAccessibilityElement", "2004": selected ? 8 : 0]
            return AXNode(index: Int(centerY), parent: parent, role: "cell", attributes: [
                "label": label, "frame": ["x": 12.0, "y": centerY, "width": 122.0, "height": 32.0],
                "nativeAttributes": attrs
            ])
        }
        return [
            AXNode(index: 0, parent: nil, role: "table",
                   attributes: ["nativeAttributes": ["5003": "UIInputSwitcherTableView"]]),
            row("简体拼音", centerY: 168), row("English (US)", centerY: 72, selected: true), row("Emoji", centerY: 204),
            row("日本語", centerY: 120), row("Settings…", centerY: 1),
            row("Another keyboard", centerY: 52, selected: true, parent: 1)
        ]
    }

    func testOnlyLiveSystemMenuSuppliesSourcesAndOrder() throws {
        let nodes = switcherRows()
        let menu = try XCTUnwrap(KeyboardMenu(nodes: nodes))
        XCTAssertEqual(menu.sources, [.latin, .other("日本語"), .pinyin, .emoji])
        XCTAssertEqual(menu.distance(to: .pinyin), 2)
        XCTAssertEqual(menu.distance(to: .latin), 0)
        XCTAssertNil(menu.distance(to: .other("العربية")))
        XCTAssertNil(KeyboardMenu(nodes: Array(nodes.dropFirst())))
    }

    func testMovesWithinOneHeldChordWithoutLateCorrectiveKeystrokes() throws {
        let menu = try XCTUnwrap(KeyboardMenu(nodes: switcherRows()))
        let transport = KeyboardTransport()
        var now = 0.0
        let hid = NativeHIDAdapter(
            transport: transport, cancellation: NativeCancellation(), wait: { now += $0 }, uptime: { now })
        try hid.prepare()
        try hid.prepareKeyboard()
        var reads = 0
        let selected = try hid.selectKeyboard(read: {
            reads += 1
            // AX can still report the previous highlight after the selector has closed.
            return menu
        }, choose: { _ in .pinyin }, checkHealth: {})
        XCTAssertEqual(selected, .pinyin)
        XCTAssertEqual(reads, 1)
        let keys: [[UInt8]] = [[224], [224, 44], [224], [224, 81], [224], [224, 81], [224], []]
        XCTAssertEqual(transport.reports.map { $0.prefix(31) },
                       keys.map { NativeKeyboard.report($0, timestamp: 0).prefix(31) })
        XCTAssertFalse(hid.keysDown)
    }

    func testSourceChangeFailureOnlyReleasesHeldKeys() throws {
        let transport = KeyboardTransport()
        let hid = NativeHIDAdapter(transport: transport, cancellation: NativeCancellation())
        try hid.prepare()
        try hid.prepareKeyboard()
        transport.failSend = true
        XCTAssertThrowsError(try hid.selectKeyboard(read: { nil }, choose: { _ in .pinyin }, checkHealth: {})) {
            XCTAssertEqual(($0 as? ActionFailure)?.possiblyExecuted, true)
        }
        XCTAssertTrue(hid.inputUncertain)
        XCTAssertTrue(hid.releaseUncertain)
        XCTAssertEqual(transport.reports.count, 2)
    }

    func testDelayedMenuKeepsItsInventoryWithoutMovingTheCaretOrBlockingInput() throws {
        let menu = try XCTUnwrap(KeyboardMenu(nodes: switcherRows()))
        let transport = KeyboardTransport()
        var now = 0.0
        let hid = NativeHIDAdapter(
            transport: transport, cancellation: NativeCancellation(), wait: { now += $0 }, uptime: { now })
        try hid.prepare()
        try hid.prepareKeyboard()
        var available = Set<KeyboardSource>()
        let source = try hid.selectKeyboard(read: {
            now += 2.5
            return menu
        }, choose: { sources in
            available = sources
            return .pinyin
        }, checkHealth: {})
        XCTAssertTrue(available.contains(.pinyin))
        XCTAssertEqual(source, .unknown)
        XCTAssertFalse(hid.keysDown)
        XCTAssertFalse(hid.inputUncertain)
        _ = try hid.type([[0x04]], checkHealth: {})
        let keys: [[UInt8]] = [[224], [224, 44], [224], [], [4], []]
        XCTAssertEqual(transport.reports.map { $0.prefix(31) },
                       keys.map { NativeKeyboard.report($0, timestamp: 0).prefix(31) })
    }

    func testLateHighlightAfterOneArrowNeverSendsTheNextArrowToTheEditor() throws {
        let menu = try XCTUnwrap(KeyboardMenu(nodes: switcherRows()))
        let transport = KeyboardTransport()
        var now = 0.0
        let hid = NativeHIDAdapter(
            transport: transport, cancellation: NativeCancellation(), wait: { now += $0 }, uptime: { now })
        try hid.prepare()
        try hid.prepareKeyboard()
        let source = try hid.selectKeyboard(read: { menu }, choose: { _ in .pinyin }, checkHealth: {
            if transport.reports.count == 5 { now += 2 }
        })
        XCTAssertEqual(source, .unknown)
        XCTAssertFalse(hid.keysDown)
        let keys: [[UInt8]] = [[224], [224, 44], [224], [224, 81], [224], []]
        XCTAssertEqual(transport.reports.map { $0.prefix(31) },
                       keys.map { NativeKeyboard.report($0, timestamp: 0).prefix(31) })
    }

}

// MARK: - Mixed input and restoration

extension NativeKeyboardSessionTests {
    func testOnlyNavigatingToAThirdSourceNeedsAnIndependentPicker() throws {
        var current = KeyboardSource.latin
        var now = 10.0
        let session = NativeKeyboardSession(initial: .init(source: current, multiline: false), menu: { nil },
            observe: { .init(source: current, multiline: false) }, select: { _, choose in
                current = choose([.pinyin, .latin, .emoji])
                return current
            }, exitEmoji: {}, clock: { now })
        try session.change(to: .pinyin)
        XCTAssertEqual(session.selectorAfter, 0)
        XCTAssertEqual(session.separatorAfter, 11.8, accuracy: 0.001)
        now = 14
        try session.change(to: .latin)
        XCTAssertEqual(session.selectorAfter, 11.8, accuracy: 0.001)
        now = 16
        try session.change(to: .emoji)
        XCTAssertEqual(session.selectorAfter, 16.4, accuracy: 0.001)
        XCTAssertEqual(session.separatorAfter, 17.8, accuracy: 0.001)
    }

    func testDynamicRouteSwitchesOncePerBoundaryAndRestoresOriginal() throws {
        var current = KeyboardSource.latin
        var destinations = [KeyboardSource]()
        let initial = NativeKeyboardSession.State(source: current, multiline: true)
        let session = NativeKeyboardSession(initial: initial, menu: { nil }, observe: {
            .init(source: current, multiline: true)
        }, select: { _, select in
            current = select([.latin, .pinyin, .other("Other")])
            destinations.append(current)
            return current
        }, exitEmoji: { XCTFail("Not an Emoji panel") })
        let input = TextInputPlanner(text: "茶AB-8南", mode: "append", canInsert: false, canSetValue: true)
        guard case .keyboard(let plan) = try session.resolve(input) else { return XCTFail("Expected keyboard") }
        var modes = [String]()
        let driver = KeyboardComposition(mode: "append", change: session.change, read: { remaining in
            .init(keyboard: .init(pinyin: true, choices: [.init(key: "1", word: String(remaining))]), value: nil)
        }, send: {
            guard case .keys(_, let mode, _) = $0 else { return [:] }
            modes.append(mode)
            return [:]
        })
        _ = try driver.run(plan)
        let result = session.finish(canSend: true)
        XCTAssertEqual(destinations, [.pinyin, .latin, .pinyin, .latin])
        XCTAssertEqual(result["sourceRestoration"] as? String, "observed")
        XCTAssertEqual(modes.first, "append")
        XCTAssertTrue(modes.dropFirst().allSatisfy { $0 == "insert" })
    }

    func testLayoutChangeRetainsAvailableEncodersForLaterSegments() throws {
        let session = NativeKeyboardSession(initial: .init(source: .latin, multiline: true), menu: { nil },
            observe: { .init(source: .pinyin, multiline: true) },
            select: { _, choose in choose([.pinyin, .latin]) }, exitEmoji: {})
        let input = TextInputPlanner(text: "R-4\n春天\nQ-5", mode: "replace", canInsert: false, canSetValue: true)
        guard case .keyboard(let plan) = try session.resolve(input) else { return XCTFail("Lost available layout") }
        XCTAssertEqual(plan.pieces.first, .source(.latin))
        XCTAssertTrue(plan.pieces.contains(.source(.pinyin)))
    }

    func testMissingEncoderChoosesOnceBeforeEditing() throws {
        let session = NativeKeyboardSession(initial: .init(source: .latin, multiline: true), menu: { nil },
            observe: { .init(source: .latin, multiline: true) }, select: { _, choose in
                choose([.latin, .emoji, .other("English (UK)")])
            }, exitEmoji: {})
        let input = TextInputPlanner(text: "Cat汉", mode: "insert", canInsert: false, canSetValue: true)
        guard case .paste = try session.resolve(input) else { return XCTFail("Cannot transcribe without Pinyin") }
        XCTAssertEqual(session.finish(canSend: true)["sourceRestoration"] as? String, "observed")
    }

    func testEmojiRestorationReturnsToUnderlyingLayoutFirst() throws {
        var now = KeyboardSource.emoji
        var visited = [KeyboardSource]()
        let initial = NativeKeyboardSession.State(source: .emoji, multiline: false, beneathEmoji: .pinyin)
        let session = NativeKeyboardSession(initial: initial, menu: { nil }, observe: {
            .init(source: now, multiline: true)
        }, select: { _, choose in
            now = choose([.pinyin, .latin, .emoji])
            visited.append(now)
            return now
        }, exitEmoji: { now = .pinyin })
        let request = TextInputPlanner(text: "ABC-2", mode: "replace", canInsert: true, canSetValue: false)
        guard case .keyboard = try session.resolve(request) else { return XCTFail("Expected keyboard") }
        let result = session.finish(canSend: true)
        XCTAssertEqual(visited, [.latin, .pinyin, .emoji])
        XCTAssertEqual(result["sourceRestoration"] as? String, "requested")
    }

    func testInPlaceEditDoesNotOpenSwitcherOrRestoreOnUncertainDispatch() throws {
        var changes = 0
        let input = TextInputPlanner(text: "Red 2", mode: "insert", canInsert: false, canSetValue: false)
        let session = NativeKeyboardSession(initial: .init(source: .latin, multiline: true), menu: { nil },
            observe: { .init(source: .pinyin, multiline: true) },
            select: { _, _ in changes += 1; return .pinyin }, exitEmoji: { XCTFail("Unexpected panel") })
        _ = try session.resolve(input)
        XCTAssertEqual(changes, 0)
        try session.change(to: .pinyin)
        XCTAssertEqual(session.finish(canSend: false)["sourceRestoration"] as? String, "unconfirmed")
        XCTAssertEqual(changes, 1)
    }

    func testPanelReturnUsesTheLiveSourceAfterCompositionAndToleratesMissingAX() throws {
        for source in [KeyboardSource.latin, .unknown] {
            var now = KeyboardSource.emoji
            var selections = [KeyboardSource]()
            let initial = NativeKeyboardSession.State(source: .emoji, multiline: false, beneathEmoji: .pinyin)
            let session = NativeKeyboardSession(initial: initial, menu: { nil }, observe: {
                now == .unknown ? nil : .init(source: now, multiline: true)
            }, select: { _, choose in
                now = choose([.latin, .pinyin, .emoji])
                selections.append(now)
                return now
            }, exitEmoji: { now = .pinyin })
            let input = TextInputPlanner(text: "42", mode: "insert", canInsert: false, canSetValue: true)
            _ = try session.resolve(input)
            now = source
            let receipt = session.finish(canSend: true)
            XCTAssertEqual(selections, source == .latin ? [.pinyin, .emoji] : [.emoji])
            XCTAssertEqual(receipt["sourceRestoration"] as? String, "requested")
        }
    }

    func testSpacesAreLiteralWithNoTemporaryCharacters() {
        XCTAssertEqual(KeyboardComposition.literalSpaces([[4], [44], [44], [44], [5]]),
                       [[4], [44], [80], [44], [79], [80], [44], [79], [5]])
    }

    func testAdjacentSpacesAcrossSegmentsPreserveBothAndNeverReplaceTwice() throws {
        let prefix = String(repeating: "a", count: NativeKeyboard.compositionSegment - 1)
        let plan = try XCTUnwrap(KeyboardTextPlan(prefix + "  b \n a", layout: .init(pinyin: false, lineBreak: true)))
        var reports = [[UInt8]](), modes = [String]()
        let driver = KeyboardComposition(mode: "replace", read: { _ in
            XCTFail("No candidate needed")
            return .init(keyboard: nil, value: nil)
        }, send: { operation in
            if case .keys(let keys, let mode, _) = operation {
                modes.append(mode)
                reports.append(contentsOf: keys)
            }
            return [:]
        })
        _ = try driver.run(plan)
        XCTAssertEqual(modes.first, "replace")
        XCTAssertTrue(modes.dropFirst().allSatisfy { $0 == "insert" })
        XCTAssertEqual(Array(reports.dropFirst(prefix.count)), [[44], [80], [44], [79], [5], [44], [40], [44], [4]])
    }
}

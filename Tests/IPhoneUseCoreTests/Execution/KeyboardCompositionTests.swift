import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class KeyboardCompositionTests: XCTestCase {
    typealias View = KeyboardComposition.View

    private let layout = SystemKeyboard.Layout(keys: ["选拼音", "换行"], role: "text_view")

    private func view(_ value: String, _ words: [String] = []) -> View {
        let choices = words.enumerated().map { SystemKeyboard.Choice(key: String($0.offset + 1), word: $0.element) }
        return View(keyboard: SystemKeyboard(pinyin: true, choices: choices), value: value)
    }

    func testPlansWholeWordsAndPreservesMixedBoundaries() throws {
        let pieces = try XCTUnwrap(KeyboardTextPlan("Cloud 7北京，\n上海42。", layout: layout)).pieces
        XCTAssertEqual(pieces, [
            .literal("Cloud"), .keys(" 7"), .convert(.init(text: "北京", keys: "beijing")), .keys(","),
            .lineBreak, .convert(.init(text: "上海", keys: "shanghai")), .keys("42.")
        ])
        let paragraphs = try XCTUnwrap(KeyboardTextPlan("Latin\n\n78\n", layout:
            .init(keys: ["Return"], role: "text_view")))
        XCTAssertEqual(paragraphs.pieces, [.keys("Latin"), .lineBreak, .lineBreak, .keys("78"), .lineBreak])
    }

    func testNumberAndUnitUsePhraseContextWithoutAnIsolatedKeycapChoice() throws {
        let plan = try XCTUnwrap(KeyboardTextPlan("七台8", layout: layout))
        XCTAssertEqual(plan.pieces, [.convert(.init(text: "七台", keys: "qitai")), .keys("8")])
        var frames = [view("qitai", ["其他", "7️⃣", "七", "七台"])]
        var sent = [[UInt8]]()
        let engine = KeyboardComposition(mode: "insert", read: { _ in frames.removeFirst() }, send: {
            guard case .keys(let reports, _, _) = $0 else { throw NativeInputFrames.stale }
            sent += reports
            return [:]
        })
        _ = try engine.run(plan)
        XCTAssertEqual(sent, try NativeKeyboard.keys(for: "qitai48", mode: "insert"))
    }

    func testPhraseCanCommitItsPrefixAndFinishWithFreshCandidates() throws {
        let plan = try XCTUnwrap(KeyboardTextPlan("七台", layout: layout))
        var frames = [view("qitai", ["其他", "七"]), view("七tai", ["太", "抬", "台"])]
        var sent = [[UInt8]]()
        let engine = KeyboardComposition(mode: "insert", read: { _ in frames.removeFirst() }, send: {
            guard case .keys(let reports, _, _) = $0 else { throw NativeInputFrames.stale }
            sent += reports
            return [:]
        })
        let facts = try engine.run(plan)
        XCTAssertEqual(sent, try NativeKeyboard.keys(for: "qitai23", mode: "insert"))
        XCTAssertEqual((facts["composition"] as? [String: Int])?["selections"], 2)
    }

    func testOnlyNewlyInsertedWordsCanReplaceCandidateSelection() throws {
        let plan = try XCTUnwrap(KeyboardTextPlan("北京7", layout: layout))
        for (before, value, needsChoice) in [
            ("北京", "beijing北京", true), ("北京", "北京北京", false),
            ("起点🌲北京", "起点🌲beijing北京", true), ("起点🌲末尾", "起点🌲北京末尾", false),
            ("末尾", "末尾北京", false), ("北方", "北京北方", false), ("北方", "北京", false)
        ] {
            var sent = [[UInt8]]()
            let engine = KeyboardComposition(mode: "insert", originalValue: before, read: { _ in
                self.view(value, ["背景", "北京"])
            }, send: {
                guard case .keys(let reports, _, _) = $0 else { throw NativeInputFrames.stale }
                sent += reports
                return [:]
            })
            _ = try engine.run(plan)
            let sequence = needsChoice ? "beijing27" : "beijing7"
            XCTAssertEqual(sent, try NativeKeyboard.keys(for: sequence, mode: "insert"), value)
        }
    }

    func testSelectsMethodForEntirePayloadBeforeFirstKey() throws {
        for text in ["Hello🙂", "文字\t", "abc\r\n", "é", "\u{2028}", ""] {
            XCTAssertNil(KeyboardTextPlan(text, layout: layout))
        }
        XCTAssertNil(KeyboardTextPlan("中文", layout: .init(keys: ["space"], role: "text_view")))
        for role in ["text_field", "search_field"] {
            XCTAssertNil(KeyboardTextPlan("A\nB", layout: .init(keys: ["return"], role: role)))
        }
        for keys: Set<String> in [["search"], ["return", "发送"], ["换行", "Search"], ["send"], []] {
            XCTAssertNil(KeyboardTextPlan("A\nB", layout: .init(keys: keys, role: "text_view")))
        }
    }

    func testOneEditingShortcutAndSeparateIMESelectionsWithoutApplicationReturn() throws {
        let plan = try XCTUnwrap(KeyboardTextPlan("蓝Sky28", layout: layout))
        var frames = [view("lan", ["兰", "蓝"]), view("蓝Sky", ["斯", "Sky"])]
        var modes = [String]()
        var keys = [[UInt8]]()
        let engine = KeyboardComposition(mode: "replace", read: { _ in frames.removeFirst() }, send: {
            guard case .keys(let reports, let mode, _) = $0 else { throw NativeInputFrames.stale }
            modes.append(mode)
            keys += reports
            return ["editingShortcutQueued": mode != "insert"]
        })
        let facts = try engine.run(plan)
        XCTAssertEqual(modes, ["replace", "insert", "insert", "insert", "insert"])
        XCTAssertEqual(keys, try NativeKeyboard.keys(for: "lan2Sky228", mode: "insert"))
        XCTAssertFalse(keys.contains(NativePressKey.returnKey.usages))
        XCTAssertEqual(facts["textInputMethod"] as? String, "ime-hid")
        XCTAssertEqual(facts["editingShortcutQueued"] as? Bool, true)
        XCTAssertEqual(facts["charactersQueued"] as? Int, keys.count)
        XCTAssertNil(facts["pasteboard"])
        XCTAssertNil(facts["pasteShortcutQueued"])
    }

    func testDelayedStripExpandsOnceAndUsesOnlyTheCurrentCandidate() throws {
        let arrow = ScreenRect(CGRect(x: 300, y: 610, width: 42, height: 45))
        let cell = ScreenRect(CGRect(x: 112, y: 544, width: 30, height: 40))
        var marked = SystemKeyboard(pinyin: true, choices: [.init(key: "1", word: "兰")])
        marked.expand = arrow
        var full = marked
        full.cells = [.init(word: "蓝", rect: cell)]
        var frames = [view("la"), View(keyboard: marked, value: "lan"), View(keyboard: full, value: "lan")]
        var boxes = [ScreenRect]()
        var inputs = 0
        let engine = KeyboardComposition(mode: "insert", read: { _ in frames.removeFirst() }, send: {
            switch $0 {
            case .touch(let rect): boxes.append(rect)
            case .scroll: XCTFail("No collection was visible")
            case .keys: inputs += 1
            }
            return [:]
        })
        let facts = try engine.run(XCTUnwrap(KeyboardTextPlan("蓝", layout: layout)))
        XCTAssertEqual(inputs, 1)
        XCTAssertEqual(boxes, [arrow, cell])
        XCTAssertEqual(facts["contactReleaseQueued"] as? Bool, true)
    }

    func testPagesThroughTheKeyboardWithoutReplayingSpellingOrAStalePage() throws {
        let grid = ScreenRect(CGRect(x: 25, y: 420, width: 300, height: 164))
        let target = ScreenRect(CGRect(x: 60, y: 500, width: 47, height: 41))
        func page(_ word: String) -> View {
            var strip = SystemKeyboard(pinyin: true, choices: [])
            strip.grid = grid
            strip.cells = [.init(word: word, rect: target)]
            return View(keyboard: strip, value: "hai")
        }
        var frames = [page("还"), page("还"), page("孩"), page("海")]
        var actions = [String]()
        let engine = KeyboardComposition(mode: "insert", read: { _ in frames.removeFirst() }, send: { operation in
            switch operation {
            case .keys: actions.append("keys")
            case .scroll(let area):
                XCTAssertEqual(area, grid)
                actions.append("scroll")
            case .touch(let cell):
                XCTAssertEqual(cell, target)
                actions.append("select")
            }
            return [:]
        })
        let result = try engine.run(XCTUnwrap(KeyboardTextPlan("海", layout: layout)))
        XCTAssertEqual(actions, ["keys", "scroll", "scroll", "select"])
        XCTAssertEqual((result["composition"] as? [String: Int])?["scrolls"], 2)
        XCTAssertNil(result["pasteboard"])
    }

    func testNoReplayOrClipboardAfterPartialDispatch() throws {
        var sends = 0
        let engine = KeyboardComposition(mode: "append", read: { _ in throw NativeInputFrames.stale }, send: { _ in
            sends += 1
            return ["editingShortcutQueued": true]
        })
        let plan = try XCTUnwrap(KeyboardTextPlan("北京88", layout: layout))
        XCTAssertThrowsError(try engine.run(plan)) { error in
            let failure = error as? ActionFailure
            XCTAssertEqual(failure?.possiblyExecuted, true)
            XCTAssertEqual(failure?.requiresObservation, true)
            XCTAssertEqual(failure?.result?["charactersQueued"] as? Int, 7)
            XCTAssertEqual(failure?.result?["editingShortcutQueued"] as? Bool, true)
            XCTAssertNil(failure?.result?["pasteboard"])
        }
        XCTAssertEqual(sends, 1)
    }

    func testExplicitLineBreaksFollowTheSelectedWordAndNeverSubmitAtTheEnd() throws {
        let plan = try XCTUnwrap(KeyboardTextPlan("蓝\n\n12", layout: layout))
        var sent = [[UInt8]]()
        var modes = [String]()
        let engine = KeyboardComposition(mode: "append", read: { _ in
            self.view("lan", ["蓝"])
        }, send: {
            guard case .keys(let reports, let mode, _) = $0 else { throw NativeInputFrames.stale }
            sent += reports
            modes.append(mode)
            return ["editingShortcutQueued": mode != "insert"]
        })
        let facts = try engine.run(plan)
        let expected = try NativeKeyboard.keys(for: "lan1", mode: "insert")
            + [NativePressKey.returnKey.usages, NativePressKey.returnKey.usages]
            + NativeKeyboard.keys(for: "12", mode: "insert")
        XCTAssertEqual(sent, expected)
        XCTAssertEqual(modes.first, "append")
        XCTAssertTrue(modes.dropFirst().allSatisfy { $0 == "insert" })
        XCTAssertEqual((facts["composition"] as? [String: Int])?["lineBreaks"], 2)
        XCTAssertNil(facts["pasteboard"])
    }

    func testPreviousExpansionDoesNotConfirmTheReleaseOfAnUncertainCandidateTouch() throws {
        let box = ScreenRect(CGRect(x: 140, y: 562, width: 42, height: 44))
        var strip = SystemKeyboard(pinyin: true, choices: [])
        strip.expand = box
        var expanded = SystemKeyboard(pinyin: true, choices: [])
        expanded.cells = [.init(word: "绿", rect: box)]
        var frames = [strip, expanded]
        var contacts = 0
        let engine = KeyboardComposition(mode: "insert", read: { _ in
            View(keyboard: frames.removeFirst(), value: "lv")
        }, send: {
            guard case .touch = $0 else { return [:] }
            contacts += 1
            if contacts == 1 { return ["contactReleaseQueued": true] }
            throw ActionFailure(code: "native_input_uncertain", description: "Unconfirmed touch",
                                possiblyExecuted: true, requiresObservation: true, result: ["cleanup": ["ok": false]])
        })
        let plan = try XCTUnwrap(KeyboardTextPlan("绿", layout: layout))
        XCTAssertThrowsError(try engine.run(plan)) { error in
            let result = (error as? ActionFailure)?.result
            XCTAssertNil(result?["contactReleaseQueued"])
            XCTAssertEqual(result?["transportStatus"] as? String, "uncertain")
            XCTAssertEqual((result?["cleanup"] as? [String: Bool])?["ok"], false)
        }
        XCTAssertEqual(contacts, 2)
    }

    func testPartialSecondReportKeepsOriginalShortcutAndUncertainRelease() throws {
        let plan = try XCTUnwrap(KeyboardTextPlan("海3", layout: layout))
        var sends = 0
        let engine = KeyboardComposition(mode: "replace", read: { _ in self.view("hai", ["海"]) }, send: { _ in
            sends += 1
            if sends == 1 { return ["editingShortcutQueued": true] }
            throw ActionFailure(
                code: "native_input_uncertain", description: "Lost release", possiblyExecuted: true,
                requiresObservation: true, result: ["charactersQueued": 1, "editingShortcutQueued": false])
        })
        XCTAssertThrowsError(try engine.run(plan)) { error in
            let failure = error as? ActionFailure
            XCTAssertEqual(failure?.result?["charactersQueued"] as? Int, 4)
            XCTAssertEqual(failure?.result?["editingShortcutQueued"] as? Bool, true)
            XCTAssertEqual(failure?.result?["transportStatus"] as? String, "uncertain")
            XCTAssertNil(failure?.result?["keyboardReleaseQueued"])
            XCTAssertEqual(failure?.possiblyExecuted, true)
        }
        XCTAssertEqual(sends, 2)
    }

    func testNeverChoosesAnUnrelatedWordOrALiteralPrefix() throws {
        let keyboard = try XCTUnwrap(view("blue", ["blu", "布"]).keyboard)
        XCTAssertNil(KeyboardSelection("blue"[...], literal: true, keyboard: keyboard))
        XCTAssertNil(KeyboardSelection("色"[...], literal: false, keyboard: keyboard))
        var sends = 0
        let engine = KeyboardComposition(mode: "insert", read: { _ in self.view("se", ["色彩"]) }, send: { _ in
            sends += 1
            return [:]
        })
        XCTAssertThrowsError(try engine.run(XCTUnwrap(KeyboardTextPlan("色", layout: layout))))
        XCTAssertEqual(sends, 1)
    }
}

extension KeyboardCompositionTests {
    func testReplacementAlwaysStartsWithTheRequestedEditingShortcut() throws {
        let requested = "北京"
        let plan = try XCTUnwrap(KeyboardTextPlan(requested, layout: layout))
        var modes = [String]()
        let engine = KeyboardComposition(mode: "replace", originalValue: "北海", read: {
            XCTAssertEqual(String($0), requested)
            return self.view("beijing", [requested])
        }, send: {
            guard case .keys(_, let mode, _) = $0 else { throw NativeInputFrames.stale }
            modes.append(mode)
            return [:]
        })
        let facts = try engine.run(plan)
        XCTAssertEqual(modes, ["replace", "insert"])
        XCTAssertEqual(facts["textMode"] as? String, "replace")
        XCTAssertNil(facts["usedExistingSelection"])
    }
}

extension KeyboardCompositionTests {
    func testLatinSpellingNeverSearchesPagesOfPhoneticConversions() throws {
        let box = ScreenRect(CGRect(x: 10, y: 530, width: 304, height: 136))
        var strip = SystemKeyboard(pinyin: true, choices: [.init(key: "1", word: "播")])
        strip.expand = box
        var operations = [String]()
        var reads = 0
        let engine = KeyboardComposition(mode: "insert", read: { _ in
            reads += 1
            var current = strip
            if reads > 1 {
                current.grid = box
                current.cells = [.init(word: String(reads), rect: box)]
            }
            return View(keyboard: current, value: "bo\u{2006}ld")
        }, send: {
            switch $0 {
            case .keys: operations.append("keys")
            case .touch: operations.append("expand")
            case .scroll: operations.append("scroll")
            }
            return [:]
        })
        let plan = try XCTUnwrap(KeyboardTextPlan("bold", layout: layout))
        XCTAssertThrowsError(try engine.run(plan)) { error in
            XCTAssertEqual((error as? ActionFailure)?.code, "native_ime_selection")
            XCTAssertEqual((error as? ActionFailure)?.result?["keyboardReleaseQueued"] as? Bool, true)
        }
        XCTAssertEqual(operations, ["keys", "expand"])
        XCTAssertEqual(reads, 2)
    }
}

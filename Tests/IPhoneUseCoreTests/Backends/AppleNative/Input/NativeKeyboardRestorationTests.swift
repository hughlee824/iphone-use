import XCTest
@testable import IPhoneUseCore

final class NativeKeyboardRestorationTests: XCTestCase {
    private typealias State = NativeKeyboardSession.State

    func testMissedMiddleSwitchCorrectsLayoutBeforeSendingAnySpelling() throws {
        var active = KeyboardSource.latin
        var targets = [KeyboardSource]()
        var recoveryReads = 0
        let session = NativeKeyboardSession(
            initial: .init(source: active, multiline: true), menu: { nil },
            observe: { active == .emoji ? nil : State(source: active, multiline: true) },
            select: { _, choose in
                let source = choose([.latin, .pinyin, .emoji])
                targets.append(source)
                if targets.count == 2 {
                    active = .emoji
                    return .unknown
                }
                active = source
                return active
            }, exitEmoji: {}, recover: {
                recoveryReads += 1
                return State(source: active, multiline: true, beneathEmoji: .latin)
            })
        let request = TextInputPlanner(text: "Q7\n茶\nN5", mode: "replace", canInsert: false, canSetValue: true)
        guard case .keyboard(let plan) = try session.resolve(request) else { return XCTFail("Expected keyboard") }
        var spellings = 0
        var replaces = 0
        let driver = KeyboardComposition(mode: "replace", change: session.change, read: { text in
            .init(keyboard: .init(pinyin: true, choices: [.init(key: "1", word: String(text))]), value: nil)
        }, send: { operation in
            guard case .keys(_, let mode, let spelling) = operation else { return [:] }
            if mode == "replace" { replaces += 1 }
            if spelling {
                XCTAssertEqual(active, .pinyin)
                spellings += 1
            }
            return [:]
        })
        _ = try driver.run(plan)
        let result = session.finish(canSend: true)
        XCTAssertEqual(targets, [.latin, .pinyin, .pinyin, .latin])
        XCTAssertEqual(recoveryReads, 1)
        XCTAssertEqual(spellings, 1)
        XCTAssertEqual(replaces, 1)
        XCTAssertEqual(result["sourceCorrectionsBeforeTyping"] as? Int, 1)
        XCTAssertEqual(result["sourceRestoration"] as? String, "observed")
    }

    func testUnresolvedLayoutDoesNotBlockOrLoopOnUnreadableEvidence() throws {
        var changes = 0
        var reads = 0
        let session = NativeKeyboardSession(
            initial: .init(source: .latin, multiline: true), menu: { nil }, observe: { nil },
            select: { _, _ in changes += 1; return .unknown }, exitEmoji: {},
            recover: { reads += 1; return nil })
        try session.change(to: .pinyin)
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(reads, 1)
        let receipt = session.finish(canSend: false)
        XCTAssertEqual(receipt["sourceRestoration"] as? String, "unconfirmed")
        XCTAssertNil(receipt["sourceCorrectionAttempted"])
    }

    func testFreshEmojiEvidenceCanCorrectOnlyTheSourceAfterAnUnobservedReturn() throws {
        var selected = [KeyboardSource]()
        var reads = 0
        let session = NativeKeyboardSession(
            initial: .init(source: .pinyin, multiline: false), menu: { nil },
            observe: {
                guard selected.count != 2, let last = selected.last else { return nil }
                return State(source: last, multiline: false)
            }, select: { _, choose in
                let target = choose([.pinyin, .latin, .emoji])
                selected.append(target)
                return target
            }, exitEmoji: { XCTFail("Do not send a blind toggle") }, recover: {
                reads += 1
                return State(source: .emoji, multiline: false, beneathEmoji: .latin)
            })
        try session.change(to: .latin)
        let receipt = session.finish(canSend: true)
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(selected, [.latin, .pinyin, .pinyin])
        XCTAssertEqual(receipt["sourceChanges"] as? Int, 3)
        XCTAssertEqual(receipt["sourceCorrectionAttempted"] as? Bool, true)
        XCTAssertEqual(receipt["sourceRestoration"] as? String, "observed")
    }

    func testMissingLayoutOrEvidenceOfSuccessNeverTriggersAnotherSwitch() throws {
        let layouts: [KeyboardSource?] = [nil, .unknown, .pinyin]
        for layout in layouts {
            var calls = 0
            let session = NativeKeyboardSession(
                initial: .init(source: .pinyin, multiline: false), menu: { nil },
                observe: { calls == 1 ? State(source: .latin, multiline: false) : nil },
                select: { _, choose in
                    calls += 1
                    return choose([.pinyin, .latin])
                }, exitEmoji: {}, recover: {
                    layout.map { State(source: $0, multiline: false) }
                })
            try session.change(to: .latin)
            let receipt = session.finish(canSend: true)
            XCTAssertEqual(calls, 2)
            XCTAssertNil(receipt["sourceCorrectionAttempted"])
            let expected = layout == .pinyin ? "observed" : "requested"
            XCTAssertEqual(receipt["sourceRestoration"] as? String, expected)
        }
    }

    func testNoExtraObservationOnNormalReturnOrAfterSwitcherInterruption() throws {
        enum Failure: Error { case disconnected }
        for fail in [false, true] {
            var current = KeyboardSource.latin
            var calls = 0
            let session = NativeKeyboardSession(
                initial: .init(source: current, multiline: false), menu: { nil },
                observe: { State(source: current, multiline: false) },
                select: { _, choose in
                    calls += 1
                    if fail && calls == 2 { throw Failure.disconnected }
                    current = choose([.pinyin, .latin])
                    return current
                }, exitEmoji: {}, recover: {
                    XCTFail("A successful or interrupted return needs no new observation")
                    return nil
                })
            try session.change(to: .pinyin)
            let receipt = session.finish(canSend: true)
            XCTAssertEqual(calls, 2)
            XCTAssertEqual(receipt["sourceRestoration"] as? String, fail ? "interrupted" : "observed")
        }
    }

    func testRestoringEmojiAlsoPreservesItsUnderlyingLanguage() throws {
        var active = KeyboardSource.emoji
        var destinations = [KeyboardSource]()
        let session = NativeKeyboardSession(
            initial: .init(source: .emoji, multiline: false, beneathEmoji: .pinyin), menu: { nil },
            observe: { State(source: active, multiline: false) },
            select: { _, choose in
                active = choose([.pinyin, .latin, .emoji])
                destinations.append(active)
                return active
            }, exitEmoji: { active = .pinyin }, recover: {
                State(source: .emoji, multiline: false, beneathEmoji: .latin)
            })
        _ = try session.resolve(.init(text: "a", mode: "insert", canInsert: false, canSetValue: false))
        let result = session.finish(canSend: true)
        XCTAssertEqual(destinations.suffix(2), [.pinyin, .emoji])
        XCTAssertEqual(result["sourceCorrectionAttempted"] as? Bool, true)
        XCTAssertEqual(result["sourceRestoration"] as? String, "requested")
    }
}

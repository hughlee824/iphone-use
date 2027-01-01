import Foundation
import IPhoneUseRunnerSupport

/// One native text action. Every decision uses the current system keyboard.
/// The driver owns the editor lease, display and key/contact releases.
final class KeyboardComposition {
    struct View {
        let keyboard: SystemKeyboard?
        let value: String?
    }

    enum Operation {
        case keys([[UInt8]], mode: String, spelling: Bool)
        case touch(ScreenRect)
        case scroll(ScreenRect)
    }

    typealias Facts = [String: Any]
    private let read: (Substring) throws -> View
    private let send: (Operation) throws -> Facts
    private let clock: () -> TimeInterval
    private let change: (KeyboardSource) throws -> Void
    private let mode: String
    private let originalValue: String?
    private let requested: String?
    private var observedValue: String?
    private var reports = 0
    private var touches = 0
    private var scrolls = 0
    private var selections = 0
    private var expansions = 0
    private var lineBreaks = 0
    private var observations = 0
    private var completed = 0
    private var editingQueued = false
    private var previousSpace = false
    private var started: TimeInterval = 0

    init(mode: String, originalValue: String? = nil, requested: String? = nil,
         change: @escaping (KeyboardSource) throws -> Void = { _ in },
         read: @escaping (Substring) throws -> View, send: @escaping (Operation) throws -> Facts,
         clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.mode = mode
        self.originalValue = originalValue
        self.requested = requested
        self.change = change
        self.read = read
        self.send = send
        self.clock = clock
    }

    func run(_ plan: KeyboardTextPlan) throws -> Facts {
        started = clock()
        do {
            for piece in plan.pieces {
                // The candidate observation already binds this edit to its responder.
                // Use another view for a new choice, not to acknowledge every keystroke.
                switch piece {
                case .source(let source):
                    try change(source)
                    continue
                case .keys(let text):
                    try type(text)
                case .lineBreak:
                    try queue([NativePressKey.returnKey.usages], spelling: false)
                    previousSpace = false
                    lineBreaks += 1
                case .convert(let word):
                    try type(word.keys, spelling: true)
                    try select(word.text, literal: false)
                case .literal(let text):
                    try type(text, spelling: true)
                    try select(text, literal: true)
                }
                completed += 1
            }
            return facts()
        } catch {
            let failure = error as? ActionFailure
            guard reports > 0 || touches > 0 || failure?.possiblyExecuted == true else { throw error }
            var partial = facts()
            if let extra = failure?.result {
                partial.merge(extra) { _, new in new }
                partial["charactersQueued"] = reports + (extra["charactersQueued"] as? Int ?? 0)
                partial["editingShortcutQueued"] = editingQueued || extra["editingShortcutQueued"] as? Bool == true
            }
            partial["transportStatus"] = "uncertain"
            partial["verificationStatus"] = "uncertain"
            // An earlier release cannot acknowledge a later uncertain event.
            if failure?.possiblyExecuted == true {
                partial.removeValue(forKey: "keyboardReleaseQueued")
                partial.removeValue(forKey: "contactReleaseQueued")
            }
            let code = failure?.code ?? (error as? IPhoneUseError)?.code ?? "native_input_uncertain"
            partial["possibleClipping"] = interruption(plan, code: code, facts: partial)
            throw ActionFailure(code: code, description: """
                Text input stopped after \(completed) segments. Inspect the editor and keyboard. \
                Do not replay the input or paste over it.
                """, possiblyExecuted: true, requiresObservation: true, result: partial)
        }
    }

    private func interruption(_ plan: KeyboardTextPlan, code: String, facts: Facts) -> [String: Int]? {
        guard code == "native_ime_selection", facts["keyboardReleaseQueued"] as? Bool == true else { return nil }
        return plan.clipping(completed: completed, requested: requested, mode: mode,
                             original: originalValue, observed: observedValue)
    }

    private func facts() -> Facts {
        var result: Facts = [
            "textInputMethod": "ime-hid", "textMode": mode, "transportStatus": "sent",
            "verificationStatus": "not_checked", "charactersQueued": reports, "keyboardReleaseQueued": true,
            "editingShortcutQueued": editingQueued, "editingEffectConfirmed": false, "textCommitConfirmed": false,
            "hostStartedUptime": started, "hostCompletedUptime": clock(),
            "composition": ["segments": completed, "selections": selections, "expansions": expansions,
                            "lineBreaks": lineBreaks, "keyboardReads": observations, "touches": touches,
                            "scrolls": scrolls]
        ]
        if touches > 0 { result["contactReleaseQueued"] = true }
        return result
    }

    private func observe(_ remaining: Substring) throws -> View {
        observations += 1
        return try read(remaining)
    }

    private func queue(_ keys: [[UInt8]], spelling: Bool) throws {
        let initialMode = reports == 0 ? mode : "insert"
        let fact = try send(.keys(keys, mode: initialMode, spelling: spelling))
        reports += keys.count
        editingQueued = editingQueued || fact["editingShortcutQueued"] as? Bool == true
    }

    private func type(_ text: String, spelling: Bool = false) throws {
        let keys = try NativeKeyboard.keys(for: text, mode: "insert")
        try queue(Self.literalSpaces(keys, afterSpace: previousSpace), spelling: spelling)
        previousSpace = keys.last == [0x2c]
    }

    /// An iOS double-space shortcut can turn two spaces into a full stop.
    /// Insert each subsequent space just before its identical predecessor.
    static func literalSpaces(_ keys: [[UInt8]], afterSpace: Bool = false) -> [[UInt8]] {
        var result = [[UInt8]]()
        var precedingSpace = afterSpace
        for key in keys {
            if key == [0x2c], precedingSpace {
                result += [NativePressKey.left.usages, key, NativePressKey.right.usages]
            } else {
                result.append(key)
            }
            precedingSpace = key == [0x2c]
        }
        return result
    }

    private func touch(_ rect: ScreenRect) throws {
        _ = try send(.touch(rect))
        touches += 1
    }

    private func select(_ text: String, literal: Bool) throws {
        var remaining = text[...]
        while !remaining.isEmpty {
            guard let selection = try choice(remaining, literal: literal) else { return }
            switch selection.action {
            case .key(let key): try type(key)
            case .touch(let rect): try touch(rect)
            }
            selections += 1
            remaining = remaining.dropFirst(selection.word.count)
        }
    }

    // Inserting before existing text can leave the requested word at the end
    // while its new spelling is still active. Compare just the edited span.
    private func echoes(_ remaining: Substring, in value: String?) -> Bool {
        guard let value else { return false }
        guard mode == "insert", let before = originalValue, !before.isEmpty else {
            return value.hasSuffix(remaining)
        }
        if value.hasSuffix(remaining), !before.hasSuffix(remaining) { return true }
        let untouched = zip(value.reversed(), before.reversed()).prefix(while: ==).count
        return value.dropLast(untouched).hasSuffix(remaining)
    }

    private func choice(_ remaining: Substring, literal: Bool) throws -> KeyboardSelection? {
        var pages = KeyboardPages()
        var idleReads = 0
        while idleReads < 3 {
            let view = try observe(remaining)
            observedValue = view.value
            let echo = echoes(remaining, in: view.value)
            if echo && !literal { return nil }
            if let keyboard = view.keyboard {
                if let choice = KeyboardSelection(remaining, literal: literal, keyboard: keyboard) { return choice }
                if let move = pages.next(in: keyboard, literal: literal) {
                    switch move {
                    case .scroll(let grid):
                        _ = try send(.scroll(grid))
                        touches += 1
                        scrolls += 1
                    case .expand(let rect):
                        try touch(rect)
                        expansions += 1
                    }
                    idleReads = 0
                    continue
                }
                if literal && !echo && keyboard.grid != nil { break }
            }
            if idleReads > 0 && literal && echo && view.keyboard?.numbered != true { return nil }
            idleReads += 1
        }
        throw IPhoneUseError("native_ime_selection", "Inspect the current composition and system candidates")
    }
}

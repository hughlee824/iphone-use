import Foundation

/// A single auto edit owns its source changes. Never retain a menu, a cell
/// or a layout across requests. Restoration is independent of text delivery.
final class NativeKeyboardSession {
    struct State {
        var source: KeyboardSource
        var multiline: Bool
        var beneathEmoji: KeyboardSource?
        var space: TextInputSpace?
    }

    typealias Selector = (() -> KeyboardMenu?, (Set<KeyboardSource>) -> KeyboardSource) throws -> KeyboardSource
    private let initial: State
    private let menu: () -> KeyboardMenu?
    private let observe: () -> State?
    private let recover: () -> State?
    private let select: Selector
    private let exitEmoji: () throws -> Void
    private let clock: () -> TimeInterval
    private var current: State
    private var changes = 0
    private var correctionsBeforeTyping = 0
    private var uncertain = false
    private var lastDeparture: KeyboardSource?
    private(set) var selectorAfter: TimeInterval = 0
    private(set) var separatorAfter: TimeInterval = 0

    init(initial: State, menu: @escaping () -> KeyboardMenu?, observe: @escaping () -> State?,
         select: @escaping Selector, exitEmoji: @escaping () throws -> Void,
         recover: @escaping () -> State? = { nil },
         clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.initial = initial
        self.current = initial
        self.menu = menu
        self.observe = observe
        self.recover = recover
        self.select = select
        self.exitEmoji = exitEmoji
        self.clock = clock
    }

    func resolve(_ request: TextInputPlanner, unusedRegistration: Bool = false) throws -> TextInputPlanner.Route {
        if current.source == .emoji {
            try transition(to: .unknown) {
                try exitEmoji()
                return .unknown
            }
        }
        let start = current.source
        let multiline = current.multiline
        func plan(_ sources: Set<KeyboardSource>) -> TextInputPlanner.Route {
            request.plan(.init(current: start, available: sources, multiline: multiline))
        }
        guard start.encodesKeys else { return plan([]) }
        let preferred = plan([.latin, .pinyin])
        // On a new registration iOS can miss paste intent when Command-V
        // is the first chord. Replace and append already have a real editing
        // shortcut. A prior source change also belongs to this registration.
        if case .paste = preferred, unusedRegistration, changes == 0, request.mode == "insert" {
            let alternate: KeyboardSource = start == .pinyin ? .latin : .pinyin
            try transition(to: alternate) {
                try select(menu) { $0.contains(alternate) ? alternate : start }
            }
            return preferred
        }
        guard preferred.needsMenu(from: start) else { return preferred }
        var inventory: Set<KeyboardSource> = [start]
        var chosen = plan(inventory)
        try transition(to: preferred.firstSource ?? start) {
            try select(menu) { available in
                inventory.formUnion(available)
                chosen = plan(inventory)
                return chosen.firstSource ?? start
            }
        }
        guard current.source.encodesKeys, chosen.firstSource != current.source else { return chosen }
        // The picker can land on a different layout. Keep the other observed
        // encoders for subsequent segments. No editing shortcut has been sent.
        let live = current.source
        let revised = request.plan(.init(current: live, available: inventory.union([live]), multiline: multiline))
        // AX replacement has no keyboard segment to switch layouts before
        // retyping the selected character. Use a key available on this layout.
        if case .retype(let anchor) = revised, anchor.source != live {
            return request.plan(.init(current: live, available: [live], multiline: multiline))
        }
        return revised
    }

    func change(to destination: KeyboardSource) throws {
        try move(to: destination)
        // Control-Space may have landed in Emoji while the selector was
        // unreadable. Use the same fresh evidence as on return, before the
        // next segment has started. No evidence leaves the plan unchanged.
        if destination.encodesKeys, uncertain || current.source != destination,
           refresh(), current.source != destination {
            correctionsBeforeTyping += 1
            try move(to: destination)
        }
    }

    private func move(to destination: KeyboardSource) throws {
        guard destination != current.source, destination != .unknown else { return }
        try transition(to: destination) {
            try select(menu) { _ in destination }
        }
    }

    private func transition(to expected: KeyboardSource, act: () throws -> KeyboardSource) throws {
        let previous = current.source
        changes += 1
        uncertain = true
        // A quick toggle can return to the previous source before the old
        // picker is ready to navigate to a third one. Only that navigation
        // needs the longer interval. Elapsed typing time already counts.
        selectorAfter = separatorAfter
        if let lastDeparture, expected != lastDeparture { selectorAfter += 0.6 }
        let selected = try act()
        lastDeparture = previous
        separatorAfter = clock() + 1.8
        let target = selected == .unknown ? expected : selected
        // Emoji can hide the application AX tree. Avoid invalidating an
        // otherwise healthy lease solely to confirm a completed restoration.
        if target == .emoji {
            current.source = target
            return
        }
        var live = observe()
        if live == nil || live?.source == .unknown || (live?.source == previous && target != previous) {
            live = observe() ?? live
        }
        if let live, live.source != .unknown {
            current = live
            uncertain = false
        } else {
            current.source = target
        }
    }

    private func restore() throws {
        if initial.source == .emoji, let base = initial.beneathEmoji {
            // Committing an IME candidate can also change the active
            // layout. Pick the route back before holding Control.
            if current.source == base, let active = observe(), active.source.encodesKeys {
                current = active
            }
            try move(to: base)
        }
        try move(to: initial.source)
    }

    private func refresh() -> Bool {
        guard let live = recover(), live.source != .unknown else { return false }
        current = live
        uncertain = live.source == .emoji && initial.beneathEmoji != nil && live.beneathEmoji == nil
        return true
    }

    private var differentSource: Bool {
        if current.source != initial.source { return true }
        if initial.source == .emoji, let base = initial.beneathEmoji, let live = current.beneathEmoji {
            return live != base
        }
        return false
    }

    func finish(canSend: Bool) -> [String: Any] {
        guard changes > 0 else { return [:] }
        var result = "unconfirmed"
        var adjusted = false
        if canSend {
            do {
                try restore()
                // A late switcher highlight can leave the Emoji panel over
                // the editor. Only a fresh, recognizable layout can guide a
                // correction. No retry after a transport error or missing view.
                if uncertain || differentSource, refresh(), differentSource {
                    adjusted = true
                    try restore()
                }
                if !differentSource { result = uncertain ? "requested" : "observed" }
            } catch {
                result = "interrupted"
            }
        }
        var facts: [String: Any] = ["sourceChanges": changes, "sourceRestoration": result]
        if adjusted || correctionsBeforeTyping > 0 { facts["sourceCorrectionAttempted"] = true }
        if correctionsBeforeTyping > 0 { facts["sourceCorrectionsBeforeTyping"] = correctionsBeforeTyping }
        return facts
    }
}

extension TextInputPlanner.Route {
    func needsMenu(from source: KeyboardSource) -> Bool {
        switch self {
        case .keyboard(let route):
            return route.pieces.contains { piece in
                if case .source(let target) = piece { return source != target }
                return false
            }
        case .retype(let anchor): return anchor.source != source
        default: return false
        }
    }
}

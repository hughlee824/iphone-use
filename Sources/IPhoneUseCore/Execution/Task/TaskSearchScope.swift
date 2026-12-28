import Foundation

extension TaskTarget {
    static func scopeKey(_ caption: String) -> String? {
        let key = TaskString.key(caption)
        guard namesSearch(key), let verb = searchVerbs.first(where: { key.hasPrefix($0) }) else { return nil }
        var tail = key.dropFirst(verb.count).split(separator: " ")
        while let part = tail.first, ["in", "this", "the", "within"].contains(part) { tail.removeFirst() }
        return tail.isEmpty ? nil : tail.joined(separator: " ")
    }

    static let searchScope = IPhoneUseError(
        "task_search_scope", "Choose the search scope from the current page before entering the query"
    )

    /// An action label with a qualifier (for example "Search this folder")
    /// describes an alternate scope. It is a clue, never a partial tap match.
    static func namesSearch(_ label: String) -> Bool {
        let key = TaskString.key(label)
        return searchVerbs.contains { verb in
            guard key.hasPrefix(verb) else { return false }
            guard let first = key.dropFirst(verb.count).first else { return true }
            return !TaskString.latin(verb) || first.isWhitespace || first.isPunctuation
        }
    }
}

extension TaskPage {
    /// In a dedicated search view, the navigation prefix can already be
    /// satisfied in another language. The query still acquires focus and
    /// validates the editor value on its own live frame.
    private var hasSearchHeadingAndEditor: Bool {
        guard !frame.visual, !frame.interrupted, frame.stable, !frame.hasKeys,
              TaskStart.idle(on: self, inspectionOnly: false), !frame.elements.contains(where: \.focused),
              let editor = try? searchField(), editor.role == "search_field", editor.identity != nil,
              editor.state == "empty" || editor.state == "unknown", frame.bounds.contains(editor.box),
              editor.box.midY < frame.bounds.height * 0.28, clear(editor.center, except: editor.ref),
              searchControls.allSatisfy({ TaskTarget.isSearch($0.label) &&
                  $0.box.minY > frame.bounds.height * 0.8 }) else { return false }
        return frame.elements.contains { item in
            ["text", "static_text", "heading"].contains(item.role) && !item.disabled
                && item.box.minY > 0 && item.box.maxY <= editor.box.minY && frame.bounds.contains(item.box)
                && TaskTarget.isSearch(item.label)
        }
    }

    /// A plan may spell out the two optional controls of a scoped query.
    /// Fold only that exact prefix, on a verified title or its open menu.
    /// The query resolves each control again on the screen it actually reaches.
    func scopedSteps(_ steps: [TaskStep], criteria: TaskCriteria) -> [TaskStep] {
        if steps.count >= 2, steps[0].kind == .navigate, TaskTarget.isSearch(steps[0].text),
           steps[1].kind == .query, steps[1].before == nil, criteria.scopeTitle == nil,
           criteria.scopeType == nil, criteria.searchLabel == nil, hasSearchHeadingAndEditor {
            return Array(steps.dropFirst())
        }
        guard let title = criteria.scopeTitle, delegated || !criteria.searchScopes.isEmpty,
              let index = steps.firstIndex(where: { $0.kind == .query }), (1...2).contains(index),
              steps[..<index].allSatisfy({ $0.kind == .navigate }),
              scopeMenu(criteria) != nil || (try? scopedEntry(criteria)) != nil else { return steps }
        var names = steps[..<index].map(\.text)
        if TaskString.key(names[0]) == TaskString.key(title) { names.removeFirst() }
        if let search = names.first {
            let generic = TaskTarget.isSearch(search)
            let scoped = TaskTarget.scopeKey(search).map(criteria.searchScopes.contains) ?? false
            guard names.count == 1, generic || scoped else { return steps }
        }
        return Array(steps[index...])
    }

    /// When a named object is already open, its title can be the menu
    /// button. Resolve it on the current view, never on a list of objects.
    func scopeMenu(_ criteria: TaskCriteria) -> TaskTarget? {
        guard let title = criteria.scopeTitle, delegated || !criteria.searchScopes.isEmpty,
              namedHeading(title), searchControls.isEmpty,
              delegated || TaskStart.idle(on: self, inspectionOnly: true),
              let button = frame.elements.first(where: {
                  $0.role == "button" && (delegated || $0.identity != nil) && !$0.changesState && !$0.disabled &&
                      $0.box.midY < frame.bounds.height * 0.16 && frame.bounds.contains($0.box) &&
                      TaskString.key($0.label) == TaskString.key(title) &&
                      abs($0.center.x - frame.bounds.midX) < frame.bounds.width * 0.21
              }), clear(button.center, except: button.ref) else { return nil }
        return TaskTarget(point: button.center, source: "scope_menu", label: title)
    }

    func scopedEntry(_ criteria: TaskCriteria) throws -> TaskTarget? {
        let scopes = criteria.searchScopes
        guard !frame.interrupted, delegated || (!scopes.isEmpty && !frame.hasKeys && !frame.partial) else { return nil }
        if let heading = criteria.scopeTitle, !namedHeading(heading, menu: true) { return nil }
        let controls = searchControls
        var matches = controls.filter { item in
            TaskTarget.scopeKey(item.label).map(scopes.contains) ?? false
        }
        if delegated, matches.isEmpty, criteria.scopeTitle != nil {
            // On the named object's menu, its only Search action can omit
            // the object type or abbreviate a compound noun. A generic AX
            // wrapper at the same location is not a competing action.
            let actions = controls.filter { ["button", "link", "tab"].contains($0.role) }
            if actions.count == 1, let item = actions.first {
                if TaskTarget.isSearch(item.label) {
                    matches = actions
                } else if let noun = TaskTarget.scopeKey(item.label), let type = criteria.scopeType,
                          TaskString.key(type).split(separator: " ").contains(Substring(noun)),
                          !TaskCriteria.globalScopes.contains(noun) {
                    matches = actions
                }
            }
        }
        guard !matches.isEmpty else { return nil }
        guard let match = matches.first(where: { delegated || $0.identity != nil }),
              matches.allSatisfy({ $0.rect.matches(match.rect) || (delegated && $0.box.contains(match.center)) }),
              delegated || frame.bounds.contains(match.box), clear(match.center, except: match.ref),
              !sponsored(match.box) else {
            throw TaskTarget.searchScope
        }
        return TaskTarget(point: match.center, source: "scoped_search", label: match.label)
    }

    var searchControls: [TaskElement] {
        var result: [TaskElement] = []
        for item in frame.elements where ["button", "link", "tab", "unknown"].contains(item.role) {
            guard !item.disabled, !item.changesState, frame.bounds.contains(item.center),
                  item.label.count < 120, TaskTarget.namesSearch(item.label) else { continue }
            if let index = result.firstIndex(where: {
                TaskString.key($0.label) == TaskString.key(item.label)
                    && abs($0.center.x - item.center.x) <= 4 && abs($0.center.y - item.center.y) <= 4
            }) {
                let existing = result[index]
                if delegated && existing.role != item.role && (existing.role == "unknown" || item.role == "unknown") {
                    if existing.role == "unknown" { result[index] = item }
                } else if existing.identity == nil, item.identity != nil {
                    result[index] = item
                }
                continue
            }
            result.append(item)
        }
        return result
    }

    /// A generic label can belong to a narrower scope than its qualified
    /// neighbor. Ask for the intended scope before a local chain types text.
    func checkScope(of entry: TaskTarget) throws {
        guard !frame.hasKeys else { return }
        let separate = searchControls.contains { control in
            !control.box.insetBy(dx: -4, dy: -4).contains(entry.point)
        }
        if separate { throw TaskTarget.searchScope }
    }

    var scopeOptions: [TaskReply] {
        searchControls.prefix(8).map {
            ["reference": frame.observation + ":" + $0.ref, "label": $0.label]
        }
    }
}

extension TaskExecution {
    /// A title tap only opens navigation. Typing still requires a fresh
    /// scoped search control on the page actually reached.
    func searchMenu(on page: TaskPage) throws -> TaskPage {
        guard let controller, controller.entry == .delegated, !controller.openedMenu,
              completed.isEmpty, submitted == nil, let target = page.scopeMenu(controller.criteria)
        else { return page }
        controller.openedMenu = true
        var source = page, menu = target
        let result: TaskPage
        do {
            result = try tap(menu, on: source)
        } catch let failure as IPhoneUseError {
            source = try afterRefusedTap(failure, on: page)
            try requireContext(controller.gate, on: source)
            if try source.scopedEntry(controller.criteria) != nil { return source }
            guard let fresh = source.scopeMenu(controller.criteria) else { throw failure }
            menu = fresh
            result = try tap(menu, on: source)
        }
        return try confirmTransition(from: source, to: result, target: menu)
    }
}

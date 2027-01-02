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
    /// When a named object is already open, its title can be the menu
    /// button. Resolve it on the current view, never on a list of objects.
    func scopeMenu(_ criteria: TaskCriteria) -> TaskTarget? {
        guard let title = criteria.scopeTitle, continuous || !criteria.searchScopes.isEmpty,
              namedHeading(title), searchControls.isEmpty,
              continuous || TaskStart.idle(on: self, inspectionOnly: true),
              let button = frame.elements.first(where: {
                  $0.role == "button" && (continuous || $0.identity != nil) &&
                      $0.box.midY < frame.bounds.height * 0.16 && frame.bounds.contains($0.box) &&
                      TaskString.key($0.label) == TaskString.key(title) &&
                      abs($0.center.x - frame.bounds.midX) < frame.bounds.width * 0.21
              }), frame.bounds.contains(button.center) else { return nil }
        return TaskTarget(point: button.center, source: "scope_menu", label: title)
    }

    func scopedEntry(_ criteria: TaskCriteria) throws -> TaskTarget? {
        let scopes = criteria.searchScopes
        guard continuous || !scopes.isEmpty else { return nil }
        if let heading = criteria.scopeTitle, !namedHeading(heading, menu: true) { return nil }
        let controls = searchControls
        var matches = controls.filter { item in
            TaskTarget.scopeKey(item.label).map(scopes.contains) ?? false
        }
        if continuous, matches.isEmpty, criteria.scopeTitle != nil {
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
        guard let match = matches.first(where: { continuous || $0.identity != nil }),
              matches.allSatisfy({ $0.rect.matches(match.rect) || (continuous && $0.box.contains(match.center)) }),
              continuous || frame.bounds.contains(match.box), frame.bounds.contains(match.center) else {
            throw TaskTarget.searchScope
        }
        return TaskTarget(point: match.center, source: "scoped_search", label: match.label)
    }

    var searchControls: [TaskElement] {
        var result: [TaskElement] = []
        for item in frame.elements where ["button", "link", "tab", "unknown"].contains(item.role) {
            guard frame.bounds.contains(item.center),
                  item.label.count < 120, TaskTarget.namesSearch(item.label) else { continue }
            if let index = result.firstIndex(where: {
                TaskString.key($0.label) == TaskString.key(item.label)
                    && abs($0.center.x - item.center.x) <= 4 && abs($0.center.y - item.center.y) <= 4
            }) {
                let existing = result[index]
                if continuous && existing.role != item.role && (existing.role == "unknown" || item.role == "unknown") {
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

    var scopeOptions: [TaskReply] {
        searchControls.prefix(8).map {
            ["reference": frame.observation + ":" + $0.ref, "label": $0.label]
        }
    }
}

extension TaskExecution {
    /// A title tap only opens navigation. Typing still requires a fresh
    /// scoped search control on the page actually reached.
    func searchMenu(on page: TaskPage, identified: TaskTarget? = nil) throws -> TaskPage {
        guard let controller, !controller.openedMenu,
              completed.isEmpty || identified != nil, submitted == nil,
              let target = identified ?? page.scopeMenu(controller.criteria)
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
            let heading = controller.criteria.scopeTitle.map(source.scopedHeading) == true
            let alternate = identified != nil && heading ? source.objectMenu(controller.criteria) : nil
            guard let fresh = alternate ?? source.scopeMenu(controller.criteria) else { throw failure }
            menu = fresh
            result = try tap(menu, on: source)
        }
        let next = try confirmTransition(from: source, to: result, target: menu)
        controller.navigation.visit(menu, from: source, to: next)
        return next
    }
}

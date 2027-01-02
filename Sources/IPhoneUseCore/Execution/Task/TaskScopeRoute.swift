import Foundation

extension TaskString {
    // A heading may speak its count and accessibility hints after the name.
    // A prefix of another name is still a different destination.
    static func scopeTitle(_ caption: String, names title: String) -> Bool {
        let name = displayTitle(title)
        let label = displayTitle(caption)
        guard !name.isEmpty, label.hasPrefix(name) else { return false }
        if label == name { return true }
        let suffix = label.dropFirst(name.count).drop { $0.isWhitespace || ",，".contains($0) }
        let count = suffix.prefix { $0 != ")" && $0 != "）" }
        return count.count < suffix.count && count.count > 1 &&
            count.first.map { "(（".contains($0) } == true && count.dropFirst().allSatisfy(\.isNumber)
    }
}

extension TaskPage {
    /// A navigation bar can expose only its two outer buttons. A caption
    /// there identifies the object. It is never turned into a tap address.
    func scopedHeading(_ title: String) -> Bool {
        if namedHeading(title) { return true }
        guard delegated, !frame.visual else { return false }
        let rect = frame.bounds
        func centered(_ box: CGRect) -> Bool {
            box.midY > 20 && box.midY < rect.height * 0.16 && box.height < rect.height * 0.115 &&
                abs(box.midX - rect.midX) < rect.width * 0.21
        }
        if frame.elements.contains(where: {
            !$0.isEditor && !$0.changesState && centered($0.box) && TaskString.scopeTitle($0.label, names: title)
        }) { return true }
        if frame.navigationTitles?.contains(where: { TaskString.scopeTitle($0, names: title) }) == true { return true }
        return availableVision?.lines.contains {
            centered($0.box) && TaskString.scopeTitle($0.text, names: title)
        } == true
    }

    func scopedObject(_ title: String) -> TaskTarget? {
        let rows = frame.elements.filter {
            ($0.representsRow || ["link", "text", "button"].contains($0.role)) && !$0.changesState &&
                $0.searchCaption == nil && TaskString.scopeTitle($0.label, names: title) &&
                $0.box.midY > frame.bounds.height * 0.12 && frame.bounds.contains($0.center)
        }
        let choices = rows.map { TaskTarget(point: $0.center, source: "scope_object", label: title) }
        if !choices.isEmpty { return try? TaskTarget.one(choices) }
        let image = try? vision(wait: 0.6)
        let matches = image?.lines.filter {
            $0.box.midY > frame.bounds.height * 0.12 && frame.bounds.contains($0.box)
                && TaskString.scopeTitle($0.text, names: title)
        } ?? []
        return try? TaskTarget.one(matches.map {
            TaskTarget(point: CGPoint(x: $0.box.midX, y: $0.box.midY), source: "scope_object_image", label: title)
        })
    }

    func objectMenu(_ criteria: TaskCriteria) -> TaskTarget? {
        if let button = scopeMenu(criteria) { return button }
        let names = ["more", "details", "info", "information", "options", "更多", "详情", "詳細", "信息", "选项"]
        let controls = frame.elements.filter {
            !$0.changesState && !$0.isEditor && names.contains(TaskString.key($0.label))
                && $0.box.midY < frame.bounds.height * 0.16 && frame.bounds.contains($0.center)
                && $0.box.width < frame.bounds.width * 0.35
        }
        return try? TaskTarget.one(controls.map {
            TaskTarget(point: $0.center, source: "scope_menu", label: $0.label)
        })
    }

    /// A details pane can replace the original heading with its own title.
    /// Prefer the qualified object action to a generic toolbar magnifier.
    func objectSearch(_ criteria: TaskCriteria, inMenu: Bool = false) -> TaskTarget? {
        let specific = searchControls.filter {
            guard !$0.changesState, let noun = TaskTarget.scopeKey($0.label) else { return false }
            return TaskCriteria.globalScopes.isDisjoint(with: noun.split(separator: " ").map(String.init))
        }
        let words = Set(criteria.searchScopes.flatMap { $0.split(separator: " ").map(String.init) })
        let ranked = specific.filter { control in
            guard let name = TaskTarget.scopeKey(control.label) else { return false }
            return !words.isDisjoint(with: name.split(separator: " ").map(String.init))
        }
        var candidates = ranked.isEmpty && words.isEmpty ? specific : ranked
        // Only the menu just reached from the named object can supply a
        // different name for its scope. Don't infer synonyms from a list.
        if inMenu, candidates.isEmpty, let title = frame.navigationTitles?.first {
            let heading = TaskString.key(title).split { !$0.isLetter }
            candidates = specific.filter { item in
                guard let noun = TaskTarget.scopeKey(item.label)?.split(separator: " ").first else { return false }
                return heading.first == noun && noun.count > 1
            }
        }
        return try? TaskTarget.one(candidates.map {
            TaskTarget(point: $0.center, source: "scoped_search", label: $0.label)
        })
    }
}

extension TaskExecution {
    /// Resolve a named search as a sequence of local decisions. A scope may
    /// already be open or the app may have restored its parent list. Never
    /// carry a menu point or element across a page change.
    func enterScope(_ source: TaskPage) throws -> TaskPage? {
        guard let controller, controller.entry == .delegated, !source.frame.hasKeys,
              source.searchEditorHint?.focused != true else { return nil }
        let criteria = controller.criteria
        guard let title = criteria.scopeTitle else { return nil }
        var page = source
        if !page.scopedHeading(title), !controller.openedMenu,
           !controller.navigation.enteredObject, let object = page.scopedObject(title) {
            controller.navigation.enteredObject = true
            page = try followScope(object, on: page, controller: controller)
        }
        if page.scopedHeading(title) {
            if let entry = try page.scopedEntry(criteria) ?? page.objectSearch(criteria) {
                return try enterSearch(entry, on: page, controller: controller)
            }
            if !controller.openedMenu, let menu = page.objectMenu(criteria) {
                page = try searchMenu(on: page, identified: menu)
                controller.navigation.menuPage = page.frame.observation
            }
        }
        if controller.navigation.menuPage == page.frame.observation,
           let entry = try page.scopedEntry(criteria) ?? page.objectSearch(criteria, inMenu: true) {
            return try enterSearch(entry, on: page, controller: controller)
        }
        return page === source ? nil : page
    }

    private func followScope(_ target: TaskTarget, on page: TaskPage,
                             controller: TaskController) throws -> TaskPage {
        let result = try tap(target, on: page)
        let next = try confirmTransition(from: page, to: result, target: target)
        controller.navigation.visit(target, from: page, to: next)
        return next
    }

    private func enterSearch(_ entry: TaskTarget, on page: TaskPage,
                             controller: TaskController) throws -> TaskPage {
        let result = try openSearch(entry, on: page)
        controller.navigation.visit(entry, from: page, to: result)
        return result
    }
}

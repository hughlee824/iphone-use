import Foundation

/// Resolve labels to *this* page only. Equivalent AX paths at one point represent
/// one location. Different rows with the same name require a decision by the caller.
struct TaskTarget {
    let point: CGPoint
    let source: String
    let label: String

    static let ambiguous = IPhoneUseError("task_ambiguous", "Several distinct visible targets match")
    static let unsafe = IPhoneUseError("task_unsafe", "Use the existing tools for a state-changing control")
    static let missing = IPhoneUseError("task_target_missing", "No matching navigation target on this screen")

    static func one(_ choices: [Self], first: Bool = false) throws -> Self? {
        guard let target = choices.first else { return nil }
        guard first || choices.allSatisfy({ abs(target.point.x - $0.point.x) <= 4
            && abs(target.point.y - $0.point.y) <= 4 }) else { throw ambiguous }
        return target
    }

    static let searchVerbs = ["search", "find", "搜索", "搜尋", "查找", "rechercher", "buscar", "suchen", "検索"]

    static func isSearch(_ value: String) -> Bool {
        searchVerbs.contains(TaskString.key(value))
    }

    static func sensitive(_ label: String) -> Bool {
        let key = TaskString.key(label)
        let destructive = [
            "delete", "erase", "remove", "send", "message", "post", "share", "pay", "buy", "purchase", "subscribe",
            "accept", "confirm", "allow", "install", "download", "get", "update", "follow", "like", "call", "sign",
            "save", "edit", "reset", "enable", "disable", "cancel subscription", "unfollow", "join", "try", "order",
            "add", "unlock", "report", "start trial", "block", "clear", "mute", "turn on", "turn off", "unsubscribe"
        ]
        return destructive.contains { key == $0 || key.hasPrefix($0 + " ") }
            || ["删除", "发送", "关注", "添加", "支付", "购买", "订阅", "同意", "清空", "点赞", "保存", "允许",
                "转发", "发布", "下单", "下载", "安装", "确认", "拨打", "开启", "关闭", "修改"].contains { key.hasPrefix($0) }
    }
}

extension TaskElement {
    var directInput: Bool {
        isEditor || ["switch", "slider", "stepper", "toggle", "checkbox", "radio_button", "key",
                     "secure_text_field", "password_field"].contains(role)
    }

    var changesState: Bool {
        if directInput && !isEditor { return true }
        if ["0", "1", "on", "off", "true", "false"].contains(TaskString.key(value ?? "")) { return true }
        return TaskTarget.sensitive(label)
    }

    var isSearch: Bool {
        role == "search_field"
            || (isEditor && (TaskTarget.isSearch(label) || identifier.lowercased().contains("search")))
    }
}

extension TaskPage {
    func target(_ step: TaskStep, allowVision: Bool = true, resultsOnly: Bool = false,
                hint: CGPoint? = nil) throws -> TaskTarget? {
        if step.kind == .choose, step.resultKind != .named { return try rankedResult(step) }
        let choose = step.kind == .choose
        // A keyboard completion and a document can have exactly the same
        // title. Match the row's purpose before ranking labels. Nested AX
        // text and OCR aliases of the same completion are the same row.
        let suggestions = resultsOnly && choose ? frame.elements.compactMap {
            $0.searchCaption == nil ? nil : $0.box
        } : []
        func resultRow(_ point: CGPoint) -> Bool { !suggestions.contains { $0.contains(point) } }
        let caption = delegated && choose ? TaskString.caption(step.text) : ""
        let matches: (String) -> Bool = { label in
            if choose {
                return (TaskString.contains(label, step.text) ||
                    (caption.count >= 3 && TaskString.caption(label).contains(caption)))
                    && (self.delegated || step.terms.allSatisfy { TaskString.contains(label, $0) })
            }
            return self.sameTitle(label, step.text)
        }
        let items = frame.elements.filter { item in
            guard !item.isEditor, item.role != "key", resultRow(item.center) else { return false }
            if item.representsRow, !choose {
                return TaskString.title(item.label, matches: step.text, formatted: self.delegated)
            }
            return matches(item.label)
        }
        let selected = hint.map { point in items.filter { $0.box.contains(point) } } ?? []
        if selected.isEmpty, !items.isEmpty, let hint, let hit = try selectedRegion(
            hint, step: step, matches: matches, resultRow: resultRow) { return hit }
        let ordered = rowTargets(selected.isEmpty ? items : selected, step: step).sorted {
            ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX)
        }
        let ranked = preferredResults(ordered, step: step, label: \.label, box: \.box, hint: hint)
        let primary = ranked.filter { $0.role != "text" || choose || step.kind == .find }
        if let hit = try nativeTarget(primary, step: step) { return hit }
        if primary.count != ranked.count, let hit = try nativeTarget(ranked, step: step) { return hit }
        if !allowVision { return nil }
        if step.kind == .find { return try visualFind(step, image: vision()) }
        return try visualTarget(vision().lines.filter {
            matches($0.text) && visualTitle($0, for: step) && resultRow(CGPoint(x: $0.box.midX, y: $0.box.midY))
        }, step: step, hint: hint)
    }

    // The selected caption can be absent from AX while an unrelated
    // occurrence elsewhere has an exact label. Compare regions first.
    private func selectedRegion(_ hint: CGPoint, step: TaskStep,
                                matches: (String) -> Bool, resultRow: (CGPoint) -> Bool) throws -> TaskTarget? {
        guard let image = try? vision(wait: 0.45) else { return nil }
        let nearby = image.lines.filter { line in
            line.box.insetBy(dx: -15, dy: -16).contains(hint) && matches(line.text) &&
                visualTitle(line, for: step) && resultRow(CGPoint(x: line.box.midX, y: line.box.midY))
        }
        return try visualTarget(nearby, step: step, hint: hint)
    }

    func visualFind(_ step: TaskStep, image: TaskVision) throws -> TaskTarget? {
        guard step.kind == .find, !image.fastReading else { return nil }
        return try visualTarget(image.lines.filter { sameTitle($0.text, step.text) }, step: step)
    }

    func nativeTarget(_ items: [TaskElement], step: TaskStep) throws -> TaskTarget? {
        var choices: [TaskTarget] = []
        for item in items where !item.disabled && frame.bounds.contains(item.center) {
            if step.kind != .find {
                guard !item.directInput else { throw TaskTarget.unsafe }
                guard navigable(item) else { throw navigationQuestion }
                guard delegated || item.representsRow || ["button", "link", "text", "tab", "static_text", "heading"]
                    .contains(item.role) else { continue }
            }
            let box = item.box
            let outsideResults = box.midY < frame.bounds.height * 0.12 || box.height > frame.bounds.height * 0.6
            if step.kind == .choose && ((!delegated && outsideResults) || sponsored(box)) {
                continue
            }
            // Aim at the title side of wide result rows, away from trailing accessory actions.
            let titleX = box.width > frame.bounds.width * 0.6 ? box.minX + box.width * 0.32 : box.midX
            let title = try resultTitle(item, for: step)
            let point = title ?? CGPoint(x: titleX, y: box.midY)
            if step.kind != .find && !clear(point, except: item.ref) { throw TaskTarget.unsafe }
            let source = title == nil ? "ax" : "ax_ocr"
            choices.append(TaskTarget(point: point, source: source, label: item.label))
            // A find only reports presence. For an explicit first match
            // the remaining rows cannot change the chosen destination.
            if step.kind == .find || step.first { return choices.first }
        }
        return try TaskTarget.one(choices, first: step.first)
    }

    private func visualTarget(_ items: [TaskLine], step: TaskStep, hint: CGPoint? = nil) throws -> TaskTarget? {
        let eligible = items.filter { line in
            ((delegated && step.kind != .find) || line.confidence >= 0.65) && frame.bounds.contains(line.box) &&
                line.box.midY > frame.bounds.height * 0.05
        }.sorted { ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX) }
        var hits: [TaskTarget] = []
        for item in preferredResults(eligible, step: step, label: \.text, box: \.box, hint: hint) {
            let point = CGPoint(x: item.box.midX, y: item.box.midY)
            if step.kind != .find {
                guard navigableTitle(item.text) else { throw navigationQuestion }
                guard clear(point), !sponsored(item.box),
                      delegated || step.kind == .choose || TaskTarget.isSearch(step.text) || isNavigation(at: point)
                else {
                    throw TaskTarget.unsafe
                }
            }
            hits.append(TaskTarget(point: point, source: "ocr", label: item.text))
            if step.kind == .find || step.first { return hits.first }
        }
        return try TaskTarget.one(hits, first: step.first)
    }

    func clear(_ point: CGPoint, except ref: String? = nil) -> Bool {
        let screen = frame.bounds
        guard screen.insetBy(dx: 7, dy: 12).contains(point) else { return false }
        return !frame.elements.contains { item in
            item.ref != ref && item.box.contains(point) && (!navigable(item) || item.disabled || item.isEditor)
        }
    }

    func isNavigation(at point: CGPoint) -> Bool {
        frame.elements.contains { item in
            item.box.contains(point) && ["cell", "table_row", "link", "tab"].contains(item.role)
        }
    }
}

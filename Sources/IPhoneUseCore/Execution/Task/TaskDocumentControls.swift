import Foundation

/// Only an in-content lookup asks for these affordances. An address field or
/// generic app search does not establish a document scope. No app identifiers,
/// coordinates from earlier pictures or inferred keyboard focus are needed.
struct TaskDocumentControls {
    enum Tool: String {
        case menu, find, outline, next, previous, close

        static func identify(_ label: String, inMenu: Bool) -> Self? {
            let title = TaskString.key(label).trimmingCharacters(in: CharacterSet(charactersIn: "…. "))
            // Only menu launchers can have a secondary function after the title.
            switch MenuState.title(title) {
            case "document menu", "page menu", "document options", "page options", "view options",
                 "页面菜单", "网页菜单", "文档菜单", "頁面選單", "文件選單", "ページメニュー": return .menu
            default: break
            }
            switch title {
            case "find in page", "find on page", "find in document", "find on this page", "find in this document",
                 "search document", "search this document", "search in document", "search in page",
                 "在页面上查找", "在页面中查找", "在网页中查找", "在此页上查找", "在文档中查找", "页内查找",
                 "在網頁中尋找", "在頁面上尋找", "ページ内検索", "in seite suchen", "rechercher sur la page",
                 "buscar en la página": return .find
            case "find", "查找", "尋找": return inMenu ? .find : nil
            case "table of contents", "document outline", "show table of contents", "目录", "目錄", "文档大纲",
                 "目次", "inhaltsverzeichnis", "table des matières", "índice": return .outline
            case "next result", "next match", "find next", "下一个结果", "下一个匹配项", "查找下一个",
                 "下一個結果", "次の検索結果": return .next
            case "previous result", "previous match", "find previous", "上一个结果", "上一个匹配项",
                 "查找上一个", "上一個結果", "前の検索結果": return .previous
            case "done", "close", "close find", "close search", "完成", "关闭", "關閉", "完了": return .close
            default: return nil
            }
        }
    }

    struct MenuState {
        let name: String
        let detail: String

        static func title(_ text: String) -> String {
            String(text.prefix { !",，".contains($0) }).trimmingCharacters(in: .whitespaces)
        }

        init(_ label: String, value: String?) {
            let text = TaskString.key(label).trimmingCharacters(in: CharacterSet(charactersIn: "…. "))
            let base = Self.title(text)
            let hint = text.dropFirst(base.count).trimmingCharacters(in: CharacterSet(charactersIn: ",， "))
            let extra = TaskString.key(value ?? "")
            name = base
            detail = extra.isEmpty || extra == text || extra == base || extra == hint
                ? hint : [hint, extra].filter { !$0.isEmpty }.joined(separator: ", ")
        }

        var description: String { detail.isEmpty ? name : name + ", " + detail }

        func newMode(after other: Self) -> Bool {
            // A missing AX qualifier on either frame is not itself a mode change.
            name == other.name && !detail.isEmpty && !other.detail.isEmpty && detail != other.detail
        }

        // A secondary action can temporarily take over the toolbar. A hint in
        // the accessibility label alone does not imply that it is showing.
        func displayed(beside point: CGPoint, on page: TaskPage) -> Bool {
            guard !detail.isEmpty else { return false }
            return (page.labels + (page.availableVision?.lines ?? [])).contains { line in
                abs(line.box.midY - point.y) <= max(18, line.box.height) && line.key == detail
            }
        }
    }

    struct Bar {
        let field: TaskElement?
        let count: String?
        let total: Int?
        let next: TaskTarget?
        let close: TaskTarget?
        let strip: CGRect?

        var text: String? { field?.value.flatMap { $0.isEmpty ? nil : $0 } }
        var empty: Bool { text == nil || (count == nil && TaskTarget.isSearch(text ?? "")) }
        var noResult: Bool { total == 0 }
        var hasOtherResults: Bool { (total ?? 0) > 1 }
    }

    private var targets: [Tool: [TaskTarget]] = [:]
    private(set) var bar: Bar?
    private(set) var menuState: MenuState?

    init(_ page: TaskPage, image: TaskVision? = nil, inMenu: Bool = false, openedFind: Bool = false) {
        let frame = page.frame
        for item in frame.elements where !item.directInput && !item.changesState {
            guard let tool = Tool.identify(item.label, inMenu: inMenu),
                  item.role != "text" || inMenu || item.disclosure != nil else { continue }
            targets[tool, default: []].append(TaskTarget(point: item.center, source: "document_" + tool.rawValue,
                                                        label: item.label))
            if tool == .menu, menuState?.detail.isEmpty ?? true {
                menuState = MenuState(item.label, value: item.value)
            }
        }
        // The same menu text can be drawn without any AX node. Avoid
        // interpreting prose in the middle of a document as toolbar controls.
        if let image, !image.fastReading {
            for line in image.lines {
                guard let tool = Tool.identify(line.text, inMenu: inMenu),
                      inMenu || line.box.midY < image.height * 0.15 || line.box.midY > image.height * 0.85,
                      !frame.elements.contains(where: { $0.directInput && $0.box.intersects(line.box) })
                else { continue }
                if targets[tool]?.first?.source != "document_" + tool.rawValue {
                    let point = CGPoint(x: line.box.midX, y: line.box.midY)
                    targets[tool, default: []].append(TaskTarget(point: point, source: "visual_" + tool.rawValue,
                                                                label: line.text))
                }
            }
        }
        if menuState == nil, let launcher = target(.menu) {
            menuState = MenuState(launcher.label, value: nil)
        }
        readBar(page, image: image, openedFind: openedFind)
    }

    private mutating func readBar(_ page: TaskPage, image: TaskVision?, openedFind: Bool) {
        let frame = page.frame
        let next = target(.next)
        let pair = next != nil && target(.previous) != nil
        let named = frame.elements.first { $0.isEditor && Tool.identify($0.label, inMenu: false) == .find }
        if openedFind || pair || named != nil {
            let field = named ?? frame.elements.first { item in
                guard item.role != "secure_text_field", item.role != "password_field" else { return false }
                let inStrip = next.map { abs($0.point.y - item.center.y) < max(24, item.box.height / 2) }
                    ?? (item.isSearch || item.focused == true)
                return inStrip && (item.isSearch || item.isEditor ||
                    (item.role == "unknown" && item.value != nil && item.box.width > frame.bounds.width * 0.22))
            }
            let counter = (page.labels + (image?.lines ?? [])).first { line in
                let aligned = next.map { abs($0.point.y - line.box.midY) < 30 } ?? openedFind
                return aligned && Self.isCount(line.key)
            }
            if pair || field != nil || counter != nil || frame.hasKeys {
                // The current index can be padded or still zero while matches are loading.
                let total = counter?.key.split(whereSeparator: { !$0.isNumber }).last.flatMap { Int($0) }
                let center = next?.point.y ?? field?.center.y ?? counter?.box.midY
                let close = target(.close).flatMap { candidate -> TaskTarget? in
                    guard let center, abs(candidate.point.y - center) <= 36 else { return nil }
                    return candidate
                }
                let strip = center.map { CGRect(x: 0, y: $0 - 30, width: frame.bounds.width, height: 60) }
                bar = Bar(field: field, count: counter?.text, total: total, next: next,
                          close: close, strip: strip)
            }
        }
    }

    private static func isCount(_ text: String) -> Bool {
        text.range(of: #"^\s*\d+\s*(?:of|/|共|sur|von|de)\s*\d+\s*$"#, options: .regularExpression) != nil
    }

    func target(_ tool: Tool) -> TaskTarget? { try? TaskTarget.one(targets[tool] ?? []) }

    var hasChoices: Bool { targets[.find] != nil || targets[.outline] != nil || targets[.menu] != nil }

    var entry: (Tool, TaskTarget)? {
        for tool in [Tool.find, .outline, .menu] where targets[tool] != nil {
            return target(tool).map { (tool, $0) }
        }
        return nil
    }
}

import Foundation
import IPhoneUseRunnerSupport

/// Only recognize the system keyboard in the current responder's AX snapshot.
/// App suggestions, row positions and the user's locale are not input methods.
struct SystemKeyboard: Codable {
    static let submitKeys: Set<String> = ["send", "post", "发送", "傳送", "送出", "发布", "發佈", "submit"]
    static let navigationKeys = submitKeys.union(["go", "done", "next", "完成", "前往", "下一项", "下一項"])
    static let newlineKeys: Set<String> = ["return", "换行", "換行", "newline"]

    struct Layout {
        let pinyin: Bool
        let lineBreak: Bool

        init(pinyin: Bool, lineBreak: Bool) {
            self.pinyin = pinyin
            self.lineBreak = lineBreak
        }

        init(keys: Set<String>, role: String) {
            pinyin = !keys.isDisjoint(with: ["选拼音", "選拼音", "拼音", "Pinyin"])
            lineBreak = role == "text_view" && keys.contains { newlineKeys.contains($0.lowercased()) }
                && !keys.contains { TaskTarget.isSearch($0) || navigationKeys.contains($0.lowercased()) }
        }
    }

    struct Choice: Codable, Equatable {
        let key: String
        let word: String
    }

    let pinyin: Bool
    let choices: [Choice]
    var searchAction: Bool?
    // The strip can be narrower than its contents. Coordinates belong
    // only to this snapshot. Keep unnumbered IME cells separate from keys.
    struct Cell: Codable {
        let word: String
        let rect: ScreenRect
    }
    var cells: [Cell]?
    var expand: ScreenRect?
    var grid: ScreenRect?
    var numbered: Bool { choices.contains { $0.key != " " } }

    static func keyLabels(_ nodes: [AXNode], owner pid: Int) -> Set<String> {
        Set(nodes.compactMap { node in
            guard node.role == "key", node.enabled != false, node.confirmedLocalProcessID == pid,
                  elementClass(node) == "UIAccessibilityElementKBKey",
                  node.attributes["visible"] as? Bool != false,
                  node.attributes["structurallyHidden"] as? Bool != true,
                  node.attributes["hidden"] as? Bool != true else { return nil }
            return node.label.filter { !$0.isWhitespace }
        })
    }

    static func project(_ nodes: [AXNode], screen: CGRect, png: Data? = nil) -> Self? {
        guard let input = AXNode.keyboardFocus(in: nodes) else { return nil }
        return project(nodes, input: input, screen: screen, png: png)
    }

    static func project(_ nodes: [AXNode], input: AXNode, screen: CGRect, png: Data? = nil) -> Self? {
        guard let pid = input.confirmedLocalProcessID,
              ["search_field", "text_field", "text_view"].contains(input.role) else { return nil }
        let keys = keyLabels(nodes, owner: pid)
        let cells = nodes.filter { node in
            guard node.role == "cell", node.enabled != false, node.confirmedLocalProcessID == pid,
                  elementClass(node) == "TUICandidateCell", node.attributes["visible"] as? Bool == true,
                  node.attributes["hidden"] as? Bool != true, let box = NativeTextResponder.rect(node),
                  !box.isEmpty, screen.contains(box) else { return false }
            return true
        }
        // The soft keys move below the screen once hardware attaches. They
        // can identify a layout but never supply a touch coordinate.
        let pinyin = Layout(keys: keys, role: input.role).pinyin
        let search = keys.contains(where: TaskTarget.isSearch) && !keys.contains {
            otherActions.contains(TaskString.key($0))
        }
        guard pinyin || !cells.isEmpty || search else { return nil }
        var choices = cells.compactMap { choice($0, nodes: nodes, pid: pid) }
        if choices.isEmpty, let png,
           let word = selectedWord(cells, input: input, screen: screen, png: png) {
            choices = [Choice(key: " ", word: word)]
        }
        var keyboard = Self(pinyin: pinyin, choices: choices, searchAction: search ? true : nil)
        keyboard.attachStrip(cells, nodes: nodes, pid: pid, screen: screen)
        return keyboard
    }

    private mutating func attachStrip(_ visible: [AXNode], nodes: [AXNode], pid: Int, screen: CGRect) {
        guard !visible.isEmpty else { return }
        grid = Self.collection(visible, nodes: nodes, owner: pid, screen: screen)
        let bounds = grid?.cgRect ?? screen
        cells = visible.compactMap { item in
            guard !item.identifier.isEmpty, let rect = NativeTextResponder.rect(item) else { return nil }
            let clipped = rect.intersection(bounds)
            return clipped.isEmpty ? nil : Cell(word: item.identifier, rect: ScreenRect(clipped))
        }
        expand = Self.expander(nodes, owner: pid, screen: screen)
    }

    // The expanded keyboard can contain many more rows than AX publishes.
    // Only scroll the actual visible collection enclosing the candidate cells.
    private static func collection(_ cells: [AXNode], nodes: [AXNode], owner pid: Int, screen: CGRect) -> ScreenRect? {
        guard let first = cells.first, let index = first.parent, nodes.indices.contains(index),
              let cell = NativeTextResponder.rect(first), cells.allSatisfy({ $0.parent == index }) else { return nil }
        let view = nodes[index]
        guard elementClass(view) == "TUICandidateCollectionView", view.confirmedLocalProcessID == pid,
              view.attributes["hidden"] as? Bool != true, let rect = NativeTextResponder.rect(view),
              rect.height > cell.height * 1.5, screen.contains(rect), rect.intersects(cell) else { return nil }
        return ScreenRect(rect)
    }

    private static func expander(_ nodes: [AXNode], owner pid: Int, screen: CGRect) -> ScreenRect? {
        let arrows = nodes.compactMap { node -> ScreenRect? in
            guard node.role == "button", elementClass(node) == "TUICandidateArrowButton",
                  node.confirmedLocalProcessID == pid,
                  node.enabled != false, node.attributes["visible"] as? Bool == true,
                  node.attributes["hidden"] as? Bool != true,
                  let rect = NativeTextResponder.rect(node), !rect.isEmpty, screen.contains(rect) else { return nil }
            return ScreenRect(rect)
        }
        return arrows.count == 1 ? arrows.first : nil
    }

    private static let otherActions = navigationKeys.union(newlineKeys)

    private static func elementClass(_ node: AXNode) -> String? {
        (node.attributes["nativeAttributes"] as? [String: Any])?["5003"] as? String
    }

    // iOS can mark a floating candidate's shortcut label as non-visible
    // even while its owning cell is visible. The label is metadata only.
    private static func floating(_ cell: AXNode, in nodes: [AXNode]) -> Bool {
        var current = cell
        while let parent = current.parent, parent < current.index, nodes.indices.contains(parent) {
            current = nodes[parent]
            if elementClass(current) == "UIKeyboardCandidateInlineFloatingView" { return true }
        }
        return false
    }

    /// Take the shortcut from the visible system candidate. Never infer it from order.
    private static func choice(_ cell: AXNode, nodes: [AXNode], pid: Int) -> Choice? {
        guard !cell.identifier.isEmpty, let frame = NativeTextResponder.rect(cell),
              cell.attributes["attributeSource"] as? String == "axp-native-snapshot" else { return nil }
        var numbers = Set<String>()
        for node in nodes where node.role == "text" && node.label.utf8.count == 1 {
            guard let digit = node.label.utf8.first, (49...57).contains(digit),
                  node.attributes["hidden"] as? Bool != true,
                  elementClass(node) == "UILabel",
                  let parent = node.parent, nodes.indices.contains(parent),
                  parent == cell.index || nodes[parent].parent == cell.index,
                  node.confirmedLocalProcessID == pid, let box = NativeTextResponder.rect(node),
                  frame.contains(CGPoint(x: box.midX, y: box.midY)),
                  node.attributes["visible"] as? Bool != false || floating(cell, in: nodes) else { continue }
            numbers.insert(node.label)
        }
        guard numbers.count == 1, let number = numbers.first else { return nil }
        return Choice(key: number, word: cell.identifier)
    }

    // A semantic AX supplement can omit every numeric child. Space commits
    // the highlighted word. Never synthesize a digit from order or geometry.
    private static func selectedWord(_ cells: [AXNode], input: AXNode, screen: CGRect, png: Data) -> String? {
        guard !cells.isEmpty, let field = NativeTextResponder.rect(input), screen.contains(field),
              let pixels = try? ScreenImage(png: png) else { return nil }
        let display = ScreenRect(screen)
        guard (try? pixels.validateMapping(to: display)) != nil else { return nil }
        let highlighted = cells.filter { cell in
            guard !cell.identifier.isEmpty, let box = NativeTextResponder.rect(cell),
                  (20...68).contains(box.height), box.width >= 20,
                  min(abs(box.minY - field.maxY), abs(box.maxY - field.minY)) <= 54,
                  let rgb = try? pixels.rgb(rect: ScreenRect(box), screen: display, columns: 12, rows: 6),
                  rgb.count == 216 else { return false }
            var blue = 0
            for index in stride(from: 0, to: rgb.count, by: 3) {
                let value = Int(rgb[index + 2])
                if value > 142, value - Int(rgb[index]) > 64, value - Int(rgb[index + 1]) > 40 { blue += 1 }
            }
            return blue >= 44
        }
        return highlighted.count == 1 ? highlighted[0].identifier : nil
    }

    func prefix(of remaining: Substring) -> Choice? {
        choices.filter { candidate in
            !candidate.word.isEmpty && remaining.hasPrefix(candidate.word)
                && choices.allSatisfy { $0.key != candidate.key || $0.word == candidate.word }
        }.max { $0.word.count < $1.word.count }
    }
}

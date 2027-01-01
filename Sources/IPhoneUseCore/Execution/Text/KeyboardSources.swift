import Foundation

extension KeyboardSource {
    init(menuLabel label: String) {
        let name = label.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .filter { !$0.isWhitespace && $0 != "-" && $0 != "–" }
        switch name {
        case "简体拼音", "簡體拼音", "拼音简体", "拼音簡體", "pinyinsimplified", "simplifiedpinyin":
            self = .pinyin
        case "english(us)", "english(u.s.)", "英语(美国)", "英文(美国)", "英文(美國)", "英語(美國)":
            self = .latin
        case "emoji", "表情符号", "表情符號": self = .emoji
        default: self = .other(label)
        }
    }

    static func visible(keys: Set<String>) -> Self {
        if SystemKeyboard.Layout(keys: keys, role: "").pinyin { return .pinyin }
        let folded = Set(keys.map { $0.lowercased() })
        let alphabet = "abcdefghijklmnopqrstuvwxyz"
        if alphabet.allSatisfy({ folded.contains(String($0)) }) { return .latin }
        return .unknown
    }
}

/// The highlight in a held Control-Space menu is the *next* source. It
/// must not overwrite the remembered source from the unmodified keyboard.
struct KeyboardMenu {
    let sources: [KeyboardSource]
    let highlighted: Int

    private struct Row {
        let centerY: CGFloat
        let source: KeyboardSource
        let selected: Bool
    }

    init?(nodes: [AXNode]) {
        func attributes(_ node: AXNode) -> [String: Any] {
            node.attributes["nativeAttributes"] as? [String: Any] ?? [:]
        }
        let rows = nodes.compactMap { node -> Row? in
            guard let parent = node.parent, nodes.indices.contains(parent),
                  attributes(nodes[parent])["5003"] as? String == "UIInputSwitcherTableView",
                  let name = attributes(node)["5003"] as? String,
                  ["UITableViewCellAccessibilityElement", "UIInputSwitcherTableCell"].contains(name),
                  let frame = NativeTextResponder.rect(node), !node.label.isEmpty, !node.label.hasSuffix("…"),
                  !node.label.hasSuffix("...") else { return nil }
            let flags = (attributes(node)["2004"] as? NSNumber)?.uint64Value ?? 0
            return Row(centerY: frame.midY, source: KeyboardSource(menuLabel: node.label), selected: flags & 8 != 0)
        }.sorted { $0.centerY < $1.centerY }
        guard let selected = rows.firstIndex(where: { $0.selected }) else { return nil }
        sources = rows.map(\.source)
        highlighted = selected
    }

    func distance(to source: KeyboardSource) -> Int? {
        sources.firstIndex(of: source).map { $0 - highlighted }
    }
}

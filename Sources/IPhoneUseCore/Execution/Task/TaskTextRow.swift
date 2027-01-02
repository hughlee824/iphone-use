import Foundation
import IPhoneUseRunnerSupport

/// A reading projection, never an element. Keep the label's original bytes.
/// Duplicate subtrees often disagree about visibility and object identifiers.
struct TaskTextRow: Codable {
    struct Field: Codable {
        let text: String
        let rect: ScreenRect
        var visible: Bool
    }

    var fields: [Field]

    private struct Position: Hashable {
        let frame: CGRect
        let bytes: Data

        func hash(into hasher: inout Hasher) {
            hasher.combine(frame.minX)
            hasher.combine(frame.minY)
            hasher.combine(frame.width)
            hasher.combine(frame.height)
            hasher.combine(bytes)
        }
    }

    private struct Group {
        var fields: [Field] = []
        var positions: [Position: Int] = [:]

        mutating func add(_ field: Field) {
            let key = Position(frame: field.rect.cgRect.integral, bytes: Data(field.text.utf8))
            if let index = positions[key] {
                if field.visible { fields[index].visible = true }
            } else {
                positions[key] = fields.count
                fields.append(field)
            }
        }

        func ordered() -> TaskTextRow {
            let ordered = fields.sorted {
                let lhs = $0.rect.cgRect, rhs = $1.rect.cgRect
                return (lhs.midY, lhs.minX) < (rhs.midY, rhs.minX)
            }
            var result = [Field]()
            var start = ordered.startIndex
            while start < ordered.endIndex {
                let first = ordered[start].rect.cgRect
                let band = ordered[start...].prefix { field in
                    let rect = field.rect.cgRect
                    return rect.midY - first.midY <= min(8, min(rect.height, first.height) * 0.4)
                }
                result += band.sorted { $0.rect.cgRect.minX < $1.rect.cgRect.minX }
                start += band.count
            }
            return TaskTextRow(fields: result)
        }
    }

    // Clip to the same viewport as live controls. A field without a visibility
    // verdict can still describe a cell. It needs a local anchor before delivery.
    static func project(_ nodes: [AXNode], layout: AXListContext) -> (rows: [Self], titles: [AXNode])? {
        guard let root = nodes.first, root.role == "application",
              let process = root.confirmedLocalProcessID else { return nil }
        var excluded = Set<Int>()
        var groups = [Int: Group]()
        var titles = [AXNode]()
        var scopes = [Int?]()
        var remaining = 32_768
        for node in nodes {
            let index = node.index
            let section = ["table", "collection_view", "web_view", "scroll_view"].contains(node.role)
            scopes.append(section ? index : node.parent.flatMap { scopes[$0] })
            if node.parent.map(excluded.contains) == true || layout.hidden[index]
                || node.attributes["hidden"] as? Bool == true
                || node.attributes["externalProcessReference"] as? Bool == true
                || node.nativeProcessID.map({ $0 != process }) == true
                || ["keyboard", "key", "secure_text_field", "text_field", "text_view", "search_field"]
                    .contains(node.role)
                || AXPresentationTraits(node).contains(.secureTextField) {
                excluded.insert(index)
                continue
            }
            guard node.confirmedLocalProcessID == process else { continue }
            if layout.table[index] == nil, !node.label.isEmpty,
               ["text", "heading", "group", "static_text"].contains(node.role) {
                titles.append(node)
            }
            guard scopes[index] != nil, !layout.unlocatedRow[index],
                  let field = content(node, layout: layout), remaining >= field.text.utf8.count else { continue }
            let key = layout.row[index] ?? index
            let count = groups[key]?.fields.count ?? 0
            groups[key, default: Group()].add(field)
            if groups[key]?.fields.count != count { remaining -= field.text.utf8.count }
        }
        return (collapse(groups, nodes: nodes), titles)
    }

    // Never join fields from different parents solely because two cells
    // overlap during a transition. Only identical projections are aliases.
    private static func collapse(_ groups: [Int: Group], nodes: [AXNode]) -> [Self] {
        var rows = [Self]()
        var indices = [[Position]: Int]()
        let order = groups.keys.map { ($0, NativeTextResponder.rect(nodes[$0]) ?? .zero) }.sorted {
            ($0.1.minY, $0.1.minX, $0.0) < ($1.1.minY, $1.1.minX, $1.0)
        }
        for (owner, _) in order {
            guard let row = groups[owner]?.ordered() else { continue }
            let key = row.fields.map { Position(frame: $0.rect.cgRect.integral, bytes: Data($0.text.utf8)) }
            if let index = indices[key] {
                for field in row.fields.indices where row.fields[field].visible {
                    rows[index].fields[field].visible = true
                }
            } else {
                indices[key] = rows.count
                rows.append(row)
            }
        }
        return rows
    }

    private static func content(_ node: AXNode, layout: AXListContext) -> Field? {
        let index = node.index
        guard node.role == "text" || (node.role == "unknown" && AXPresentationTraits(node).contains(.staticText)),
              !node.isControlForListFields, node.attributes["keyboardFocus"] as? Bool != true,
              let box = NativeTextResponder.rect(node), !box.isEmpty, layout.bounds[index].contains(box)
        else { return nil }
        let text = node.label.isEmpty ? node.value as? String ?? "" : node.label
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let visible = node.attributes["visible"] as? Bool == true
        return Field(text: text, rect: ScreenRect(box), visible: visible)
    }

    /// An OCR match identifies the physical row, not the spelling to quote.
    /// In particular identical messages in two different cells are two facts.
    func evidence(id: String, vision: TaskVision?, bottom: CGFloat) -> TaskReply? {
        let fields = fields.filter { $0.rect.cgRect.maxY <= bottom }
        guard !fields.isEmpty else { return nil }
        let confirmed = fields.contains(where: \.visible)
        let anchored = confirmed || fields.contains { $0.matches(vision?.lines ?? []) }
        guard anchored else { return nil }
        return ["id": id, "fields": fields.map(\.text), "source": confirmed ? "ax" : "ax+image"]
    }
}

extension TaskTextRow.Field {
    func matches(_ lines: [TaskLine]) -> Bool {
        let frame = rect.cgRect
        let key = TaskString.key(text).filter { !$0.isWhitespace }
        guard !key.isEmpty else { return false }
        return lines.contains { line in
            let intersection = frame.insetBy(dx: -2, dy: -2).intersection(line.box)
            guard intersection.height >= min(frame.height, line.box.height) * 0.5,
                  intersection.width >= min(frame.width, line.box.width) * 0.5 else { return false }
            let value = line.key.filter { !$0.isWhitespace }
            return key == value || (min(key.count, value.count) >= 4 && (key.contains(value) || value.contains(key)))
        }
    }
}

extension TaskPage {
    /// A bar full of labels says nothing about coverage of the body. Start the
    /// same full recognizer used by reading, so later lookups can join it.
    var needsBodyText: Bool {
        guard delegated, !frame.visual, !frame.interrupted, frame.bundle != nil else { return false }
        let area = frame.bounds
        let top = area.minY + area.height * 0.17
        let bottom = min(area.maxY - area.height * 0.12, contentBottom)
        guard top < bottom else { return false }
        let covered = labels.contains { $0.box.midY > top && $0.box.midY < bottom }
        if !covered { return true }
        if !frame.partial { return false }
        return frame.textRows?.contains { row in
            !row.fields.contains(where: \.visible) && row.fields.contains {
                $0.rect.cgRect.midY > top && $0.rect.cgRect.midY < bottom
            }
        } == true
    }

    var contentBottom: CGFloat {
        guard frame.hasKeys else { return frame.bounds.maxY }
        let keys = frame.elements.filter { ["key", "keyboard"].contains($0.role) }
        return keys.map(\.box.minY).min() ?? frame.bounds.minY
    }
}

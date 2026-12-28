import Foundation
import IPhoneUseRunnerSupport

/// A child icon can describe a visible, named row. It is never tapped and
/// cannot itself supply a target, even when the row has multiple AX paths.
enum TaskDisclosure {
    static func markers(_ nodes: [AXNode]) -> [Int: ScreenRect] {
        var markers: [Int: ScreenRect] = [:]
        let names: Set<String> = ["expand", "show more", "go down", "chevron down", "展开", "展開", "向下"]
        for item in nodes where names.contains(TaskString.key(item.label)) {
            guard let parent = item.parent, nodes.indices.contains(parent),
                  ["unknown", "image", "disclosure_indicator"].contains(item.role),
                  item.attributes["hidden"] as? Bool != true, item.attributes["visible"] as? Bool != false,
                  item.attributes["externalProcessReference"] as? Bool != true,
                  let glyph = NativeTextResponder.rect(item), let row = NativeTextResponder.rect(nodes[parent]),
                  row.insetBy(dx: -2, dy: -2).contains(glyph), glyph.midX > row.midX,
                  (7...28).contains(glyph.width), (4...21).contains(glyph.height),
                  glyph.width > glyph.height else { continue }
            markers[parent] = ScreenRect(glyph)
        }
        return markers
    }

    /// Verify the descending then ascending arms of a down chevron. A
    /// right arrow (navigation), a switch or a circular button won't do.
    static func downward(_ rgb: Data) -> Bool {
        guard rgb.count == 24 * 16 * 3 else { return false }
        let light = (0..<(24 * 16)).map { index in
            let start = index * 3
            return (Int(rgb[start]) + Int(rgb[start + 1]) + Int(rgb[start + 2])) / 3
        }
        let background = (light[0] + light[23] + light[360] + light[383]) / 4
        func center(_ columns: Range<Int>) -> Double? {
            let rows = columns.flatMap { column in
                (0..<16).filter { abs(light[$0 * 24 + column] - background) > 40 }
            }
            guard rows.count >= 4 && rows.count < columns.count * 10 else { return nil }
            return Double(rows.reduce(0, +)) / Double(rows.count)
        }
        guard let left = center(2..<7), let middle = center(10..<14), let right = center(17..<22) else {
            return false
        }
        return abs(left - right) < 3 && middle > max(left, right) + 3 && middle > 8
    }
}

extension TaskPage {
    // In-place expansion may keep the title and every unrelated pixel.
    // Look for new content attached to the same row instead of requiring
    // the row to disappear or the entire screen to change.
    func expanded(_ target: TaskTarget, from prior: TaskPage) -> Bool {
        guard target.source == "inline_disclosure", !frame.hasKeys,
              let old = prior.frame.elements.first(where: {
                  $0.disclosure != nil && $0.label == target.label && $0.box.contains(target.point)
              }), let identity = old.identity else { return false }
        let known = Set(prior.labels.map(\.key))
        for row in frame.elements where row.identity == identity && row.role == old.role &&
            row.label == old.label && row.box.height > old.box.height + 6 && !row.disabled {
            if let value = row.value, value != old.value, !value.isEmpty { return true }
            if frame.elements.contains(where: {
                $0.parent == row.ref && !$0.label.isEmpty && row.box.contains($0.center) &&
                    ["text", "static_text"].contains($0.role) && !known.contains(TaskString.key($0.label))
            }) { return true }
        }
        return false
    }

    func disclosure(_ field: String, in headings: [String], continuing: Bool = false) throws -> TaskTarget? {
        guard !frame.visual, !frame.partial, !frame.interrupted, !frame.hasKeys else { return nil }
        let headers = labels.filter { line in
            headings.contains { TaskReadingEvidence.label(line.text, matches: $0) }
        }
        let rows = frame.elements.filter { item in
            item.representsRow && TaskReadingEvidence.label(item.label, matches: field)
        }
        guard let row = rows.first else { return nil }
        let above: CGFloat
        if let title = headers.first {
            guard headers.allSatisfy({ $0.box == title.box }) else { return nil }
            above = title.box.maxY
        } else {
            guard continuing, let section = row.clippedSection,
                  headings.contains(where: { TaskReadingEvidence.label(section, matches: $0) }) else { return nil }
            above = frame.bounds.height * 0.1
        }
        guard row.identity != nil, row.box.minY > above, row.box.maxY < frame.bounds.height * 0.88,
              row.box.minY - above < frame.bounds.height * 0.5,
              !frame.elements.contains(where: {
                  $0.role == "heading" && $0.box.midY > above && $0.box.midY < row.box.minY
              }),
              rows.allSatisfy({ item in
                  !item.disabled && !item.changesState && item.identity == row.identity && item.rect == row.rect
              }), !sponsored(row.box), let icon = row.disclosure, frame.bounds.contains(icon.cgRect),
              row.box.width > frame.bounds.width * 0.42 else { return nil }
        let picture = try ScreenImage(png: png())
        let inset = icon.cgRect.insetBy(dx: -1.5, dy: -1.5)
        guard frame.bounds.contains(inset),
              try TaskDisclosure.downward(picture.rgb(rect: ScreenRect(inset), screen: frame.screen,
                                                       columns: 24, rows: 16)) else { return nil }
        let step = try TaskStep(["op": "navigate", "text": field])
        guard let hit = try nativeTarget([row], step: step) else { return nil }
        return TaskTarget(point: hit.point, source: "inline_disclosure", label: row.label)
    }
}

extension TaskExecution {
    /// Resolve on the current tree, inside the requested section. If the
    /// row is unavailable the normal review still sees the collected evidence.
    func expandIfNeeded(_ step: TaskStep, on page: TaskPage, found: inout TaskReadingEvidence) throws -> TaskPage {
        guard let controller, controller.entry == .delegated, pending.count == 1,
              controller.criteria.applies(to: step),
              let field = controller.criteria.disclosure, controller.expansions.isEmpty else { return page }
        var source = try full(page)
        let image = try source.vision(wait: 0.12)
        let continuing = found.supplement(source, image: image)
        guard var target = try source.disclosure(field, in: step.terms, continuing: continuing) else { return source }
        try remember(source, controller: controller)
        controller.preserve(source, anchor: true)
        let result: TaskPage
        do {
            result = try tap(target, on: source)
        } catch let error as IPhoneUseError {
            source = try afterRefusedTap(error, on: source)
            let sameSection = try found.supplement(source, image: source.vision(wait: 0.25))
            guard let fresh = try source.disclosure(field, in: step.terms, continuing: sameSection) else {
                return source
            }
            target = fresh
            try remember(source, controller: controller)
            result = try tap(fresh, on: source)
        }
        controller.expansions.insert(field)
        return try confirmTransition(from: source, to: result, target: target)
    }
}

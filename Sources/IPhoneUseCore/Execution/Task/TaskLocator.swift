import Foundation

/// Use a point as a hint to distinguish two captions. The actual input point
/// is derived again from visible content on the current capture.
struct TaskLocator {
    let point: CGPoint
    let caption: String

    init(_ fields: TaskReply, caption: String, reviewed: Bool = false) throws {
        guard let horizontal = fields["x"] as? NSNumber, let vertical = fields["y"] as? NSNumber,
              !isJSONBool(horizontal), !isJSONBool(vertical), (0...4096).contains(horizontal.doubleValue),
              (0...4096).contains(vertical.doubleValue), reviewed || !TaskTarget.sensitive(caption)
        else { throw TaskPlan.invalid }
        point = CGPoint(x: horizontal.doubleValue, y: vertical.doubleValue)
        self.caption = caption
    }

    func locate(on page: TaskPage, decision: TaskFrame?) throws -> TaskTarget {
        let frame = page.frame
        if page.delegated, let decision { return try resolve(on: page, viewed: decision) }
        guard !frame.visual, !frame.hasKeys, !frame.interrupted, frame.bounds.contains(point),
              point.y > 0.08 * frame.bounds.height, point.y < 0.93 * frame.bounds.height,
              page.clear(point) else { throw TaskTarget.unsafe }
        if let decision, frame.observation != decision.observation {
            guard frame.display == decision.display, frame.bundle != nil, frame.bundle == decision.bundle,
                  frame.screen.matches(decision.screen) else {
                throw TaskTarget.missing
            }
        }
        let labels = try page.vision(wait: 1.1).lines.filter {
            $0.confidence >= 0.68 && TaskString.contains($0.text, caption)
                && $0.box.insetBy(dx: -15, dy: -16).contains(point)
        }
        guard let line = labels.first, labels.allSatisfy({
            $0.key == line.key && abs($0.box.midX - line.box.midX) <= 4 && abs($0.box.midY - line.box.midY) <= 4
        }) else { throw TaskTarget.missing }
        let fresh = CGPoint(x: line.box.midX, y: line.box.midY)
        guard !TaskTarget.sensitive(line.text), frame.bounds.contains(line.box), page.clear(fresh),
              !page.sponsored(line.box) else { throw TaskTarget.unsafe }
        let overlays = frame.elements.filter { $0.box.contains(fresh) && $0.box.height < 0.66 * frame.bounds.height }
        guard !overlays.contains(where: { $0.header(in: frame.bounds) || page.sponsored($0.box) }),
              !overlays.contains(where: {
                  $0.role == "button" && !matchesCaption($0, line: line)
              }) else { throw TaskTarget.unsafe }
        return TaskTarget(point: fresh, source: "caption", label: line.text)
    }

    /// A point is executable only on its original observation. On matching
    /// pixels it may distinguish live regions. All replacement coordinates
    /// come from those regions. After a layout change use the caption alone.
    private func resolve(on page: TaskPage, viewed: TaskFrame) throws -> TaskTarget {
        let current = page.frame
        // Both reading and review images belong to the task's display lease.
        // The refreshed page supplied the scoped app and controls in validate(_:).
        let imageOnly = viewed.visual && viewed.bundle == nil
        guard !current.visual, !current.interrupted, current.display == viewed.display,
              current.bundle != nil, current.bundle == viewed.bundle || imageOnly, current.screen.matches(viewed.screen)
        else { throw TaskTarget.missing }
        if current.observation != viewed.observation {
            if current.digest == viewed.digest { return try region(on: page) }
            return try page.liveCaption(caption)
        }
        guard page.navigableTitle(caption), page.clear(point), !current.elements.contains(where: {
            $0.box.contains(point) && ($0.directInput || !page.navigableIdentifier($0))
        }) else { throw TaskTarget.unsafe }
        return TaskTarget(point: point, source: "caption", label: caption)
    }

    private func region(on page: TaskPage) throws -> TaskTarget {
        guard page.navigableTitle(caption) else { throw TaskTarget.missing }
        let frame = page.frame
        // The current AX projection can own the whole panel while OCR
        // finds several copies of the same title inside or below it.
        if let pane = frame.galleryPane?.cgRect, pane.contains(point), !page.sponsored(pane) {
            let center = CGPoint(x: pane.midX, y: pane.midY)
            if page.clear(center), !frame.elements.contains(where: {
                $0.box.contains(center) && ($0.directInput || $0.role == "button" || !page.navigableIdentifier($0))
            }) {
                return TaskTarget(point: center, source: "media_pane", label: caption)
            }
        }
        return try page.liveCaption(caption, near: point)
    }

    private func matchesCaption(_ button: TaskElement, line: TaskLine) -> Bool {
        if !button.label.isEmpty { return TaskString.contains(button.label, caption) }
        // An unnamed button can own the visible caption. Never infer a
        // label for a small icon overlapping text that belongs behind it.
        return button.identity != nil && !TaskTarget.sensitive(button.identifier) &&
            button.box.contains(line.box) && button.box.contains(point) &&
            line.key == TaskString.key(caption)
    }
}

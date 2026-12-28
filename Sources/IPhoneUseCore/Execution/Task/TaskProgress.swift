import Foundation

/// Visible, same-screen content only. Headers, clocks, keyboard candidates and
/// accessibility handles are not document anchors.
struct TaskProgress {
    static func content(_ rows: [TaskLine], height: CGFloat) -> [String: CGFloat] {
        let body = rows.filter { $0.box.midY > height * 0.15 && $0.box.midY < height * 0.87 && $0.key.count >= 2 }
        return Dictionary(grouping: body, by: \.key).compactMapValues { lines in
            lines.count == 1 ? lines.first?.box.midY : nil
        }
    }

    static func moved(_ old: [String: CGFloat], _ new: [String: CGFloat], upward: Bool) -> Bool {
        let distances = old.compactMap { key, value in
            new[key].map { upward ? $0 - value : value - $0 }
        }
        return distances.contains { delta in
            delta > 10 && distances.filter { abs($0 - delta) < 7 }.count >= 2
        }
    }

    static func replaced(_ old: [String: CGFloat], _ new: [String: CGFloat]) -> Bool {
        let shared = Set(old.keys).intersection(new.keys).count
        let size = min(old.count, new.count)
        return size >= 3 && size - shared >= 2 && shared * 4 <= size * 3
    }

    let moved: Bool
    let changed: Bool
    let method: String?

    init(_ source: TaskPage, _ target: TaskPage, before: TaskVision, after: TaskVision, upward: Bool) {
        let old = Self.content(source.labels, height: before.height)
        let new = Self.content(target.labels, height: after.height)
        changed = after.advanced(from: before)
        if Self.moved(old, new, upward: upward) {
            method = "ax_shift"
        } else if after.movedText(from: before, upward: upward) {
            method = "ocr_shift"
        } else if TaskMotion.moved(before.edges, after.edges, upward: upward) {
            method = "pixel_shift"
        } else {
            moved = false
            if changed && Self.replaced(old, new) {
                method = "ax_body"
            } else if changed && after.hasNewBody(comparedTo: before) {
                method = "ocr_body"
            } else {
                method = nil
            }
            return
        }
        moved = true
    }
}

extension TaskExecution {
    func landing(from source: TaskPage, to destination: TaskPage, previous: TaskVision,
                 move: TaskScroll, lookup: (label: String, first: Bool)?) throws -> TaskPage {
        destination.prefetch()
        if let lookup, destination.frame.visual, TaskString.latin(lookup.label) {
            _ = destination.quickCaptions(wait: 0)
        }
        var page = destination
        // A release and its new observation finish the gesture. Motion,
        // page counters and OCR are reading evidence, not dispatch receipts.
        let released = consumeRelease(on: destination)
        if move.horizontal {
            return try galleryLanding(on: destination, previous: previous, move: move)
        }
        var image = try readingImage(destination, wait: 0.45, following: source)
        var verdict = TaskProgress(source, page, before: previous, after: image, upward: move.upward)
        if released {
            trace[trace.count - 1]["progress"] = verdict.method ?? (verdict.changed ? "body_changed" : "released")
            if image.textAvailable { destination.readingSample = image }
            return destination
        }
        if !verdict.changed && !verdict.moved && controller == nil { throw Self.readBoundary }
        // Directional motion on an accepted reading frame stands on its
        // own. Only a wholesale replacement needs a shared landmark.
        let replacement = controller != nil && verdict.method == "ocr_body" && image.retainsHeader(of: previous)
        let needsAnchor = !verdict.moved && !replacement
        let delayed = controller != nil && !page.frame.stable && verdict.method == nil
        if (page.frame.visual && needsAnchor) || delayed {
            // Repeat only the observation. Recompute with the returned evidence.
            page = try refresh(page)
            image = try readingImage(page, wait: 0.35)
            verdict = TaskProgress(source, page, before: previous, after: image, upward: move.upward)
        }
        if verdict.method == nil && (!image.textAvailable || !previous.textAvailable) {
            // A late OCR result can supply a missing anchor only on its own page.
            let origin = try source.vision(wait: 0.2)
            image = try page.vision(wait: 0.55)
            verdict = TaskProgress(source, page, before: origin, after: image, upward: move.upward)
        }
        if !verdict.changed && !verdict.moved { throw Self.readBoundary }
        guard let method = verdict.method else {
            throw IPhoneUseError("task_motion_unconfirmed", "Review the current screen before any further scrolling")
        }
        trace[trace.count - 1]["progress"] = method
        // A pending recognizer can finish while we process motion. Reuse
        // completed text on this page only. Never cache a timeout as text.
        if image.textAvailable { page.readingSample = image }
        return try lookupLanding(page, from: destination, image: image, previous: previous, lookup: lookup)
    }

    private func lookupLanding(_ page: TaskPage, from destination: TaskPage, image: TaskVision,
                               previous: TaskVision, lookup: (label: String, first: Bool)?) throws -> TaskPage {
        if let lookup {
            // Reuse the exact pixels that established movement. A full
            // observation already acquired to prove progress counts, too.
            if lookup.first && page.frame.visual && !image.retainsHeader(of: previous) {
                return try supplementLookup(page)
            }
            page.lookupSupplemented = page !== destination
        }
        return page
    }

    private static let readBoundary = IPhoneUseError("task_read_end",
        "No body progress. Inspect the last page before further input.")
}

import Foundation

extension TaskExecution {
    func read(_ step: TaskStep, on source: TaskPage) throws -> TaskPage {
        var page = source
        let delegated = controller?.entry == .delegated
        var found = TaskReadingEvidence(step, criteria: readingCriteria(for: step),
                                        fromOpening: delegated && justOpened(page))
        defer { if delegated && step.kind == .read { controller?.reading.append(found.summary) } }
        var index = 0
        var rebound = false
        while index <= step.limit {
            try validate(page)
            let openingList = index == 0 && pending.count == 1 && !step.upward &&
                step.minimum > 1 && justOpened(page)
            let identifiers = controller == nil ? [] : found.scanAX(page, openingList: openingList)
            if found.reason != nil { return recordMatch(page, found: found, identifiers: identifiers) }
            let lookup = delegated && step.kind == .find ? (label: step.text, first: index == 0) : nil
            guard let (image, prepared) = try prepareRead(step, on: &page, index: index, lookup: lookup != nil)
            else { return try full(page) }
            if let updated = try supplementBeforeReading(page, image: image, found: found, identifiers: identifiers) {
                page = updated
                continue
            }
            let indexHint = try step.kind == .gallery && controller != nil
                ? TaskGalleryIndex.resolve(page, image: image) : nil
            if step.kind != .find,
               let end = try collect(on: page, image: image, identifiers: identifiers,
                                     found: &found, first: index == 0) {
                return end
            }
            if step.kind == .gallery, image.isLastPage(indexHint) { break }
            guard index < step.limit else { break }
            let move = try prepared?.0 ?? TaskScroll(page, step: step, image: image, continuous: controller != nil,
                                                      gallery: indexHint)
            let visual = index + 1 < step.limit || (delegated && step.kind == .read)
            let after: TaskPage
            do {
                after = try prepared?.1 ?? scroll(move, on: page, visual: visual)
            } catch let failure as IPhoneUseError {
                guard delegated, !rebound,
                      let fresh = resumeReading(after: failure, on: page, gallery: move.horizontal)
                else { throw failure }
                page = fresh
                found.rebind()
                rebound = true
                continue
            }
            page = try landing(from: page, to: after, previous: image, move: move, lookup: lookup)
            lastInputUnresolved = false
            rebound = false
            index += 1
        }
        return try finishReading(found, on: page)
    }

    private func readingCriteria(for step: TaskStep) -> TaskCriteria {
        guard let controller else { return TaskCriteria() }
        var criteria = controller.criteria
        guard controller.entry == .delegated, step.kind == .read, !criteria.cues.isEmpty else { return criteria }
        // A query echo in a title cannot identify a detail in the article.
        // Only advisory cues change. Explicit terms and the evidence stay intact.
        if criteria.kind == .article {
            criteria.cues.removeAll { cue in controller.originalQueries.contains { TaskString.contains($0, cue) } }
        }
        // The thread has already seen the match and requested a continuation.
        // A fresh AX observation of the same line adds no new reason to pause.
        if (completed.last?["step"] as? TaskReply)?["op"] as? String == "read",
           let prior = controller.reading.last, prior["pausedFor"] as? String == "evidence_cue",
           let seen = prior["observed"] as? [String: String] {
            criteria.cues.removeAll { seen[$0] != nil }
        }
        return criteria
    }

    private func justOpened(_ page: TaskPage) -> Bool {
        guard let transition = completed.last, transition["observation"] as? String == page.frame.observation,
              let command = transition["step"] as? TaskReply, let operation = command["op"] as? String else {
            return false
        }
        return ["choose", "navigate", "point", "select"].contains(operation)
    }

    private func supplementBeforeReading(_ page: TaskPage, image: TaskVision, found: TaskReadingEvidence,
                                         identifiers: [TaskReadIdentity]) throws -> TaskPage? {
        if page.frame.visual {
            if image.possiblePrompt || (!image.textAvailable && !found.terms.isEmpty) { return try full(page) }
            return nil
        }
        // Only the view returned by the opening tap can be supplemented.
        // Even if the new image is identical, it gets read normally.
        guard page.delegated, found.step.kind == .read, justOpened(page), image.headerWithoutBody else { return nil }
        // The tree can get ahead of the pixels. Keep its labels, then use
        // a newer view for the opening image before moving past the header.
        let panel = found.step.section && page.frame.hasContentPanel
        if panel, page.frame.stable, page.frame.preview == nil { return nil }
        memory.collect(page, vision: image, terms: found.terms, identities: identifiers)
        let updated = try refresh(page, for: panel ? .openingBody : .current)
        if updated.frame.visual { updated.latinDocument = page.latinDocument }
        return updated
    }

    // A read budget limits movement. Missing terms are part of the
    // review evidence. Only supplement a text search with no readable lines.
    private func finishReading(_ found: TaskReadingEvidence, on page: TaskPage) throws -> TaskPage {
        if !page.delegated || found.step.kind != .read {
            try found.finish()
        } else if page.frame.visual, !found.step.terms.isEmpty, page.availableVision?.lines.isEmpty != false {
            return try full(page)
        }
        return page
    }

    private func recordMatch(_ page: TaskPage, found: TaskReadingEvidence,
                             identifiers: [TaskReadIdentity]) -> TaskPage {
        memory.collect(page, vision: page.availableVision, terms: found.terms, identities: identifiers)
        controller?.preserve(page, anchor: true)
        return page
    }

    private func prepareRead(_ step: TaskStep, on page: inout TaskPage, index: Int,
                             lookup: Bool) throws -> (TaskVision, (TaskScroll, TaskPage)?)? {
        if step.kind == .find, try page.target(step, allowVision: !lookup) != nil { return nil }
        if lookup {
            guard let image = try lookupRow(step, on: &page) else { return nil }
            return (image, nil)
        }
        page.prefetch()
        let started = try controller?.entry == .delegated ? nil : beginReading(step, page: page, index: index)
        let image = try readingImage(page, wait: page.frame.visual || page.labels.count < 3 ? 1.2 : 0.35)
        return (image, started)
    }

    func readingImage(_ page: TaskPage, wait: Double, following previous: TaskPage? = nil) throws -> TaskVision {
        if controller != nil, !page.frame.visual {
            let labels = page.labels.prefix(40).map(\.text).joined(separator: " ")
            page.latinDocument = labels.count >= 8 && TaskString.latin(labels)
        } else if let previous, page.frame.visual {
            page.latinDocument = previous.latinDocument
        }
        return try page.availableVision ?? page.supportingVision(wait: wait, latin: page.latinDocument)
    }

    private func beginReading(_ step: TaskStep, page: TaskPage, index: Int) throws -> (TaskScroll, TaskPage)? {
        // Only unconditional reading can overlap the first movement with OCR.
        // A stop term, missing context or direction choice needs the pixels first.
        guard index == 0, step.kind == .read, step.terms.isEmpty, controller?.criteria.cues.isEmpty != false,
              !page.frame.partial, page.frame.stable,
              !page.frame.visual else { return nil }
        let move = try TaskScroll(page, step: step, image: nil, continuous: controller != nil)
        let result = try scroll(move, on: page, visual: step.limit > 1)
        result.prefetch()
        return (move, result)
    }

    private func scroll(_ move: TaskScroll, on page: TaskPage, visual: Bool) throws -> TaskPage {
        var fields = move.fields
        fields["readingLease"] = lease
        if page.delegated { fields["taskReadingScroll"] = true }
        fields["visualReceipt"] = visual && !move.horizontal
        return try send("swipe", fields, from: page)
    }

    static let reviewBoundary = IPhoneUseError("task_read_end", "Review coverage before further navigation")
}

struct TaskScroll {
    let horizontal: Bool
    let gallery: TaskGalleryIndex?
    let upward: Bool
    let start: CGPoint
    let end: CGPoint

    var fields: TaskReply {
        ["fromX": start.x, "fromY": start.y, "toX": end.x, "toY": end.y]
    }

    init(_ page: TaskPage, step: TaskStep, image: TaskVision?, continuous: Bool = false,
         gallery: TaskGalleryIndex? = nil) throws {
        self.gallery = gallery
        let bounds = page.frame.bounds
        guard !page.frame.hasKeys, bounds.width >= 160, bounds.height >= 220 else {
            throw IPhoneUseError("task_scroll_blocked", "Need an unobstructed reading area")
        }
        horizontal = step.kind == .gallery
        upward = step.upward
        if horizontal {
            let pane = page.frame.elements.first {
                $0.role == "image" && $0.box.width > bounds.width * 0.6 && $0.box.height > bounds.height * 0.28
            }
            let area = pane?.box ?? page.frame.galleryPane?.cgRect
            guard pane != nil || image?.counter != nil || gallery != nil || (page.delegated && area != nil)
            else { throw TaskGalleryIndex.missing }
            (start, end) = try page.galleryPath(in: area, image: image)
        } else {
            let points = try Self.path(page, upward: step.upward, lines: image?.lines ?? [],
                                       scanning: continuous && step.limit > 1,
                                       longSection: page.delegated && step.section && step.limit >= 4)
            start = points.0
            end = points.1
        }
    }

    private static func path(_ page: TaskPage, upward: Bool, lines: [TaskLine],
                             scanning: Bool, longSection: Bool) throws -> (CGPoint, CGPoint) {
        let bounds = page.frame.bounds
        func landing(from start: CGPoint) -> CGFloat {
            // Keep the chosen touch-down. For a deep heading scan, reduce
            // overlap without losing the shared band between viewports.
            let usual = bounds.height * (upward ? 0.76 : 0.23)
            let reach = bounds.height * 0.56
            let deep = upward ? min(bounds.height * 0.86, start.y + reach)
                : max(bounds.height * 0.14, start.y - reach)
            return min(bounds.height - 65, max(65, longSection ? deep : usual))
        }
        let words = lines.map { $0.box.insetBy(dx: -3, dy: -4) }
        for start in page.rankedStarts(swipeUp: !upward) {
            let end = CGPoint(x: start.x, y: scanning ? landing(from: start) : bounds.height * (upward ? 0.74 : 0.32))
            if page.clear(start), !words.contains(where: { $0.contains(start) }) {
                return (start, end)
            }
        }
        // The drag starts at the hit-tested point. Its release is not a tap
        // on a second control. Try another band if the origin is occupied.
        for band in [CGFloat(0), 0.06, -0.06] {
            for fraction in [0.47, 0.33, 0.62, 0.24, 0.71] {
                let horizontal = bounds.width * fraction
                let start = CGPoint(x: horizontal, y: bounds.height * ((upward ? 0.29 : 0.73) + band))
                let finish = scanning ? landing(from: start) : bounds.height * (upward ? 0.73 : 0.29)
                if page.clear(start) { return (start, CGPoint(x: horizontal, y: finish)) }
            }
        }
        throw IPhoneUseError("task_scroll_blocked", "No clear scroll origin in the reading area")
    }
}

extension TaskVision {
    fileprivate func isLastPage(_ index: TaskGalleryIndex?) -> Bool {
        if let index, index.page == index.count { return true }
        if let counter, counter.page == counter.count { return true }
        return false
    }

    var counter: (page: Int, count: Int)? {
        for row in lines where row.box.midY < height * 0.55 {
            let parts = row.key.replacingOccurrences(of: " ", with: "").split(separator: "/")
            if parts.count == 2, let number = Int(parts[0]), let total = Int(parts[1]),
               (2...100).contains(total), (1...total).contains(number) { return (number, total) }
        }
        return nil
    }

    func turnedPage(to next: TaskVision) -> Bool {
        if let before = counter, let after = next.counter {
            return before.count == after.count && before.page + 1 == after.page
        }
        return next.retainsHeader(of: self) && next.advanced(from: self)
    }

    func movedText(from previous: TaskVision, upward: Bool) -> Bool {
        let old = Dictionary(grouping: previous.lines.filter {
            $0.box.midY > height * 0.12 && $0.box.midY < height * 0.89
        }, by: \.key)
        for row in lines where row.key.count >= 3 && row.box.midY > height * 0.12 && row.box.midY < height * 0.89 {
            guard let candidates = old[row.key], candidates.count == 1, let match = candidates.first,
                  abs(match.box.midX - row.box.midX) < 22 else { continue }
            let delta = row.box.midY - match.box.midY
            if upward ? delta > 18 : delta < -18 { return true }
        }
        return false
    }
}

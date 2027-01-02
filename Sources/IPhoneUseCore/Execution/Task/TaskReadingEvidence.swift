import Foundation

extension TaskExecution {
    func collect(on page: TaskPage, image: TaskVision, identifiers: [TaskReadIdentity],
                 found: inout TaskReadingEvidence, first: Bool) throws -> TaskPage? {
        memory.collect(page, vision: image, terms: found.terms, identities: identifiers)
        found.scan(page, image: image, identities: identifiers, delegated: controller?.entry == .delegated)
        let anchor = first || found.adjoinsOpening || !identifiers.isEmpty || found.reason != nil
        controller?.preserve(page, anchor: anchor, opening: found.isOpening)
        guard let reason = found.reason else { return nil }
        if pending.count > 1, reason.hasPrefix("short_scroll") || reason == "stationary_body" {
            controller?.browse.pause(reason, page: page, image: image, step: found.step)
            return page
        }
        if reason == "disclosure" || reason == "section_review" {
            return try expandIfNeeded(found.step, on: page, found: &found)
        }
        return page
    }

    /// Preserve the current reading window and its exact remaining swipe
    /// budget. Only a refused gesture has no effect to resolve. Re-scan the
    /// destination before considering any *new* gesture on the current view.
    func resumeReading(after failure: IPhoneUseError, on page: TaskPage, gallery: Bool) -> TaskPage? {
        let available = lastFacts["controlAvailable"] as? Bool != false && lastFacts["sessionClosing"] as? Bool != true
        guard available || current?.controlRestoredAfter == .refused,
              canRecover(failure, from: page), let live = current else { return nil }
        if gallery {
            live.galleryReview = TaskGalleryIndex.review(from: page, to: live)
            trace[trace.count - 1]["progress"] = "gallery_rebound_after_refusal"
            return live
        }
        // The gesture never left the host. Inspect the new page in the
        // normal loop, without requiring the old toolbar or body to persist.
        trace[trace.count - 1]["progress"] = "rebound_after_refusal"
        return live
    }
}

extension TaskFrame {
    var hasContentPanel: Bool {
        let middle = bounds.insetBy(dx: bounds.width * 0.2, dy: bounds.height * 0.25)
        return elements.contains {
            guard ["group", "image", "cell", "text", "static_text"].contains($0.role),
                  !$0.disabled, !$0.label.isEmpty else { return false }
            let visible = middle.intersection($0.box)
            return visible.width >= middle.width / 2 && visible.height >= middle.height / 2
        }
    }
}

/// A reading segment accumulates non-actionable evidence. Matching a label
/// can pause the reader but cannot assert completion, absence, or a value.
struct TaskReadingEvidence {
    let criteria: TaskCriteria
    let step: TaskStep
    private var condition: TaskReadCondition
    private let fromOpening: Bool
    private var firstBody: Int?
    private var boundary = TaskReadBoundary()
    private var previous: TaskVision?
    private var replacing = false
    private var sectionPage: String?
    private var sectionOffset = 0
    private var hits: [String: String] = [:]
    private var observations: [String] = []
    private var passageTop: CGFloat?
    private(set) var reason: String?

    // A heading can scroll out of view before the first passage paints.
    // Keep both for the same review, without waiting for another image.
    var isOpening: Bool {
        fromOpening && step.kind == .read && !step.upward &&
            (observations.count == 1 || observations.count == firstBody)
    }

    var adjoinsOpening: Bool {
        guard let firstBody else { return false }
        return observations.count - firstBody <= 1
    }

    init(_ step: TaskStep, criteria: TaskCriteria, fromOpening: Bool = false) {
        self.fromOpening = fromOpening
        self.step = step
        var active = criteria
        if step.section && !criteria.applies(to: step) { active = TaskCriteria() }
        if !step.section, !criteria.headings.isEmpty {
            // The labels belong to the parent section. A new list inside
            // that section does not have the same missing fields.
            active.fields = []
            active.disclosure = nil
        }
        self.criteria = active
        condition = TaskReadCondition(step)
    }

    var summary: TaskReply {
        var result: TaskReply = ["observations": observations, "observed": hits,
                                 "unseen": criteria.fields.filter { hits[$0] == nil },
                                 "requestedTerms": step.terms, "section": step.section,
                                 "termsSatisfied": !step.terms.isEmpty && condition.ready]
        result["direction"] = step.upward ? "up" : "down"
        if fromOpening { result["fromOpening"] = observations.first }
        if let firstBody { result["firstBody"] = observations[firstBody - 1] }
        result["sectionAt"] = sectionPage
        result["pausedFor"] = reason
        result["passageTop"] = passageTop
        return result
    }

    var terms: [String] { step.terms + criteria.fields + criteria.cues }
    func finish() throws {
        guard step.kind != .find, reason != nil || condition.ready else {
            throw IPhoneUseError("task_read_end", "Read limit reached. Review evidence and remaining goal.")
        }
    }

    /// A read can end on this observation before starting recognition.
    /// No permission to act follows from a matching word or identifier.
    mutating func scanAX(_ page: TaskPage, openingList: Bool = false) -> [TaskReadIdentity] {
        guard step.kind == .read, !step.locatingPassage, !step.section, !step.terms.isEmpty, !page.frame.visual
        else { return [] }
        if step.minimum > 1 {
            guard page.continuous else { return [] }
            condition.recordRows(on: page)
            if condition.ready {
                reason = "terms"
            } else if openingList, page.delegated, condition.hasListPreview(on: page) {
                reason = "list_preview"
            }
            if reason != nil { observations.append(page.frame.observation) }
            return []
        }
        let identities = TaskReadIdentity.matches(page, terms: step.terms)
        condition.match(page.labels, identities: identities, delegated: page.delegated)
        if condition.ready {
            observations.append(page.frame.observation)
            reason = "terms"
        }
        return identities
    }

    mutating func rebind() {
        // A fresh observation after a refusal has no associated displacement.
        previous = nil
        replacing = true
    }

    mutating func scan(_ page: TaskPage, image: TaskVision, identities: [TaskReadIdentity],
                       delegated: Bool) {
        condition.scan(page, image: image, identities: identities, delegated: delegated)
        let id = page.frame.observation
        observations.append(id)
        if firstBody == nil, fromOpening, step.kind == .read, !step.upward, !image.headerWithoutBody {
            firstBody = observations.count
        }
        defer { replacing = false }
        guard delegated, step.kind == .read else {
            if !step.terms.isEmpty && condition.ready { reason = "terms" }
            return
        }
        if step.locatingPassage {
            let passage = TaskPassage(page, image: image, terms: step.terms)
            if passage.hit != nil { reason = "passage" }
            if passage.offersNavigation || passage.entry != nil { reason = "outline" }
        } else {
            recordEvidence(page, image: image)
        }
        if reason == nil, let previous {
            let pause = boundary.scan(previous, image, upward: step.upward, reading: true)
            if page.frame.stable || page.frame.readingQuiet { reason = pause }
        }
        previous = image
    }

    private mutating func recordEvidence(_ page: TaskPage, image: TaskVision) {
        let lines = (page.labels + image.lines).filter {
            $0.confidence >= 0.5 && $0.box.midY > image.height * 0.10 && $0.box.midY < image.height * 0.93
        }
        if step.openingPassage, let passage = TaskReadCondition.passage(image, width: page.frame.bounds.width) {
            passageTop = passage.minY
            reason = "passage_preview"
        } else if step.section, condition.ready {
            collectSection(lines, on: page, height: image.height)
        } else if !step.terms.isEmpty && condition.ready {
            reason = "terms"
        } else if !step.section, step.minimum == 1, step.terms.isEmpty || criteria.kind == .article {
            for cue in criteria.cues where lines.contains(where: { TaskString.contains($0.text, cue) }) {
                hits[cue] = page.frame.observation
                reason = "evidence_cue"
            }
        }
    }

    private mutating func collectSection(_ lines: [TaskLine], on page: TaskPage, height: CGFloat) {
        let header = condition.header
        let justEntered = sectionPage == nil
        if justEntered { sectionPage = page.frame.observation }
        let floor = header?.box.midY ?? height * 0.1
        for field in criteria.fields where hits[field] == nil {
            if lines.contains(where: { $0.box.midY > floor && Self.label($0.text, matches: field) }) {
                hits[field] = page.frame.observation
            }
        }
        let offset = !justEntered && replacing ? max(0, sectionOffset - 1) : sectionOffset
        defer { sectionOffset = offset + 1 }
        if !criteria.fields.isEmpty, criteria.disclosure == nil, let header,
           TaskString.hasEntryArrow(header.key), hits.isEmpty {
            // A field might be inside this row. Keep the entry in view.
            // The thread can open it or continue reading the inline body.
            reason = "section_entry"
            return
        }
        if criteria.fields.isEmpty {
            if offset > 0 || floor < height * 0.62 { reason = "section" }
            return
        }
        if let label = criteria.disclosure, let row = lines.first(where: {
            $0.box.midY > floor && Self.label($0.text, matches: label)
        }), row.box.maxY < height * 0.84 {
            reason = "disclosure"
        } else if criteria.disclosure == nil && hits.count == criteria.fields.count {
            reason = "section_fields"
        } else if offset >= 1 && (criteria.disclosure == nil || !hits.isEmpty || offset >= 2) {
            // The next viewport covers the part cut off by the original
            // heading. Ask for a decision before losing a possible disclosure.
            reason = "section_review"
        }
    }

    // A full tree may fill OCR gaps in the same viewport. It never consumes
    // a swipe or starts another section. Hidden labels cannot count as evidence.
    mutating func supplement(_ page: TaskPage, image: TaskVision) -> Bool {
        let frame = page.frame
        guard let sectionPage, observations.suffix(3).contains(sectionPage), let previous,
              !frame.visual, !frame.partial, !frame.interrupted, !frame.hasKeys,
              !image.possiblePrompt
        else { return false }
        let section = frame.elements.contains { item in
            guard let label = item.clippedSection, let name = criteria.disclosure,
                  Self.label(item.label, matches: name), item.disclosure != nil else { return false }
            return step.terms.contains { Self.label(label, matches: $0) }
        }
        guard section || (!image.advanced(from: previous) && image.retainsHeader(of: previous)) else { return false }
        let lines = page.labels.filter { $0.box.midY > image.height * 0.10 && $0.box.midY < image.height * 0.93 }
        let sibling = criteria.fields.contains { field in
            field != criteria.disclosure && hits[field] != nil &&
                lines.contains { Self.label($0.text, matches: field) }
        }
        let header = lines.first { row in step.terms.contains { Self.label(row.text, matches: $0) } }
        guard header != nil || sibling else { return false }
        if observations.last != frame.observation { observations.append(frame.observation) }
        for field in criteria.fields where hits[field] == nil {
            if lines.contains(where: { $0.box.minY > (header?.box.maxY ?? 0) && Self.label($0.text, matches: field) }) {
                hits[field] = frame.observation
            }
        }
        return sibling
    }

    static func label(_ text: String, matches name: String) -> Bool {
        let title = String(text.prefix { !",，:：\n".contains($0) })
        return TaskString.key(title) == TaskString.key(name)
    }
}

import Foundation
import IPhoneUseRunnerSupport

extension TaskPage {
    // This decision is made only on the destination of a confirmed selection.
    // A full media pane can outlive the brief overlay showing page numbers.
    var hasGalleryToRead: Bool {
        guard !frame.hasKeys, !frame.interrupted, !frame.visual,
              let image = try? vision(wait: 0.65), !image.possiblePrompt else { return false }
        do {
            if let index = try TaskGalleryIndex.resolve(self, image: image) { return index.page < index.count }
        } catch { return false }
        let numbers = Set(image.lines.compactMap { line -> TaskGalleryIndex? in
            guard line.confidence >= 0.55, line.box.midX > frame.bounds.width * 0.60,
                  (0.09...0.55).contains(line.box.midY / frame.bounds.height) else { return nil }
            return TaskGalleryIndex(line.text)
        })
        if numbers.isEmpty, image.counter == nil, delegated, frame.galleryPane != nil { return true }
        guard numbers.count == 1, let number = numbers.first, let counter = image.counter else { return false }
        return number.page == counter.page && number.count == counter.count && number.page < number.count
    }
}

/// Page numbers often disappear while the caller inspects an image. Reconfirm
/// the same visible content on the new observation, never a touch location.
struct TaskGalleryIndex: Hashable {
    let page: Int
    let count: Int

    init?(_ text: String) {
        let parts = text.replacingOccurrences(of: " ", with: "").split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ $0.allSatisfy(\.isNumber) }),
              let page = Int(parts[0]), let count = Int(parts[1]),
              (2...100).contains(count), (1...count).contains(page) else { return nil }
        self.page = page
        self.count = count
    }

    static func visible(in frame: TaskFrame) -> Set<Self> {
        let bounds = frame.bounds
        return Set(frame.elements.compactMap { item in
            guard ["text", "static_text"].contains(item.role), !item.disabled,
                  item.identity != nil, item.box.width < bounds.width * 0.30,
                  item.center.x > bounds.width * 0.60,
                  (0.09...0.55).contains(item.center.y / bounds.height) else { return nil }
            return Self(item.label)
        })
    }

    enum Review {
        case confirmed(TaskGalleryIndex)
        case changed
    }

    static func review(from previous: TaskPage, to current: TaskPage) -> Review? {
        let old = previous.frame, live = current.frame
        guard let before = try? previous.vision(wait: 0) else { return .changed }
        var indices = visible(in: old)
        if case let .confirmed(index) = previous.galleryReview { indices.insert(index) }
        for line in before.lines where line.box.midX > old.bounds.width * 0.60 &&
            (0.09...0.55).contains(line.box.midY / old.bounds.height) && line.confidence >= 0.45 {
            if let number = Self(line.key) { indices.insert(number) }
        }
        guard !indices.isEmpty else { return nil }
        guard indices.count == 1, let index = indices.first, !before.possiblePrompt,
              sameContext(old, live), samePage(old, live),
              let after = try? current.vision(wait: 0.25), !after.possiblePrompt else { return .changed }
        let shown = visible(in: live)
        current.priorGalleryBody = before.body
        if !shown.isEmpty { return shown == indices ? .confirmed(index) : .changed }
        guard old.axLease == live.axLease, !old.partial, !live.partial,
              samePanel(before.body, after.body) || sameMedia(previous, current) else { return .changed }
        return .confirmed(index)
    }

    private static func sameMedia(_ previous: TaskPage, _ current: TaskPage) -> Bool {
        guard let pane = current.frame.galleryPane, pane == previous.frame.galleryPane,
              let origin = try? previous.png(), let image = try? ScreenImage(png: current.png()) else { return false }
        let media = NativeGallerySurface(pane: pane.cgRect, bounds: current.frame.bounds, source: origin)
        return media.matches(image, screen: current.frame.screen)
    }

    static func resolve(_ page: TaskPage, image: TaskVision) throws -> Self? {
        var evidence = visible(in: page.frame)
        if let review = page.galleryReview {
            guard case let .confirmed(index) = review else { throw missing }
            evidence.insert(index)
        }
        if let number = evidence.first {
            guard evidence.count == 1, !image.possiblePrompt, !page.frame.interrupted else { throw missing }
            if let shown = image.counter, number.page != shown.page || number.count != shown.count {
                throw missing
            }
            return number
        }
        return nil
    }

    static let missing = IPhoneUseError("task_gallery_missing", "Identify a visible image or page counter")

    private static func sameContext(_ old: TaskFrame, _ live: TaskFrame) -> Bool {
        guard old.observation != live.observation, let app = old.bundle, app == live.bundle,
              old.display == live.display, old.screen == live.screen,
              old.axLease?.isEmpty == false, live.axLease?.isEmpty == false,
              !old.interrupted, !live.interrupted,
              !old.hasKeys, !live.hasKeys, !old.visual, !live.visual, live.stable || live.galleryPane != nil,
              old.preview == nil || live.preview == nil || (old.preview == live.preview && old.geometry == live.geometry
                                     && old.previewOwner == live.previewOwner) else { return false }
        return live.preview == nil || (live.previewOwner != nil && live.geometry != nil)
    }

    private static func samePage(_ old: TaskFrame, _ current: TaskFrame) -> Bool {
        old.elements.contains { prior in
            guard let id = prior.identity, !prior.label.isEmpty, Self(prior.label) == nil,
                  !prior.disabled, !prior.isEditor,
                  prior.box.minY > 34, prior.box.maxY < old.bounds.height * 0.21 ||
                    prior.box.minY > old.bounds.height * 0.72 else { return false }
            return current.elements.contains { other in
                other.identity == id && prior.role == other.role && other.label == prior.label &&
                    prior.value == other.value && prior.box == other.box && !other.disabled
            }
        }
    }

    /// Reuse the normal reading samples. Native and preview captures can
    /// differ by a small color offset without the underlying image moving.
    static func samePanel(_ previous: Data, _ current: Data) -> Bool {
        guard previous.count == current.count, previous.count >= 3, previous.count.isMultiple(of: 3) else {
            return false
        }
        let prior = Array(previous), live = Array(current)
        let count = prior.count / 3
        var varied = false
        for channel in 0...2 {
            let pixels = stride(from: channel, to: prior.count, by: 3)
            var total = 0, changes = 0
            for offset in pixels {
                if offset >= 3, abs(Int(live[offset]) - Int(live[offset - 3])) > 24 { changes += 1 }
                total += Int(live[offset]) - Int(prior[offset])
            }
            varied = varied || (changes >= 4 && changes * 100 > count)
            let shift = total / count
            guard abs(shift) <= 14 else { return false }
            var residual = 0, changed = 0
            for offset in pixels {
                let delta = abs(Int(live[offset]) - Int(prior[offset]) - shift)
                residual += delta
                if delta > 16 { changed += 1 }
            }
            guard residual <= 6 * count, changed * 1000 <= 12 * count else { return false }
        }
        return varied
    }
}

extension TaskScroll {
    func confirmedTurn(on page: TaskPage, before: TaskVision, after: TaskVision) -> Bool {
        guard !page.frame.interrupted, !page.frame.hasKeys, !after.possiblePrompt else { return false }
        guard let gallery else { return before.turnedPage(to: after) }
        let numbers = TaskGalleryIndex.visible(in: page.frame)
        if let current = numbers.first {
            guard numbers.count == 1, gallery.count == current.count, current.page == gallery.page + 1 else {
                return false
            }
        }
        if let current = after.counter {
            return gallery.count == current.count && current.page == gallery.page + 1
        }
        return !numbers.isEmpty
    }
}

extension TaskExecution {
    /// A new, consecutive page number suffices even on two similar images.
    /// A moving video or a fading counter alone cannot confirm a page turn.
    func galleryLanding(on destination: TaskPage, previous: TaskVision, move: TaskScroll) throws -> TaskPage {
        var page = destination
        for attempt in 0...1 {
            let image = try page.vision(wait: 1.2)
            if move.confirmedTurn(on: page, before: previous, after: image) {
                return page
            }
            guard controller?.entry == .delegated, attempt == 0, !image.possiblePrompt,
                  !page.frame.hasKeys, !page.frame.interrupted else { break }
            page = try refresh(page)
        }
        throw IPhoneUseError("task_gallery_unconfirmed", "Check page changes before another swipe")
    }
}

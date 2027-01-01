import Foundation

/// Feedback about a reading route, independent of dispatch receipts.
/// Only content already read for this step is used. No extra AX or image requests.
final class TaskBrowseProgress {
    struct View {
        let id: String
        let image: TaskVision
        let rows: [String: CGFloat]

        init(id: String, image: TaskVision, labels: [TaskLine]) {
            self.id = id
            self.image = image
            let text = TaskProgress.content(image.lines, height: image.height)
            rows = text.count >= 3 ? text : TaskProgress.content(labels, height: image.height)
        }

        /// A timer or a video may change while the surrounding text stays
        /// put. Conversely a repeated label can be moving with the list.
        func matches(_ prior: View) -> Bool {
            guard image.height == prior.image.height,
                  !TaskProgress.moved(prior.rows, rows, upward: true),
                  !TaskProgress.moved(prior.rows, rows, upward: false) else { return false }
            let fixed = rows.compactMap { key, position -> CGFloat? in
                guard let earlier = prior.rows[key], abs(position - earlier) < 7 else { return nil }
                return position
            }
            if fixed.count >= 3, let low = fixed.min(), let high = fixed.max(),
               high - low > image.height * 0.16 {
                if fixed.count * 3 >= max(rows.count, prior.rows.count) * 2 { return true }
                if TaskMotion.stableRegions(prior.image.edges, image.edges) { return true }
            }
            return !TaskProgress.replaced(prior.rows, rows) && image.sameBody(as: prior.image)
        }
    }

    private var recent: [View] = []
    private var stationary: [TaskReply] = []
    private var last: (view: View, move: TaskScroll)?
    private(set) var feedback: TaskReply?
    private(set) var events: [TaskReply] = []
    private(set) var alternate: CGPoint?

    func reset() {
        last = nil
        recent.removeAll()
        stationary.removeAll()
        alternate = nil
        feedback = nil
    }

    func reviewed() {
        feedback = nil
    }

    func endSegment() {
        last = nil
        alternate = nil
        stationary.removeAll()
    }

    /// Store a path only once the normal device layer resolved the gesture.
    func departed(_ page: TaskPage, image: TaskVision, move: TaskScroll) {
        guard !move.horizontal else { return }
        let sample = View(id: page.frame.observation, image: image, labels: page.labels)
        last = (sample, move)
        if recent.last?.id != sample.id { recent.append(sample) }
        if recent.count > 12 { recent.removeFirst() }
        alternate = nil
    }

    func arrival(_ page: TaskPage, image: TaskVision, step: TaskStep, canContinue: Bool) -> String? {
        guard let (prior, move) = last else { return nil }
        last = nil
        let view = View(id: page.frame.observation, image: image, labels: page.labels)
        let path: TaskReply = ["from": prior.id, "to": view.id, "startX": move.start.x, "startY": move.start.y,
                               "direction": move.upward ? "up" : "down"]
        if view.matches(prior) {
            stationary.append(path)
            if stationary.count == 1, canContinue,
               let other = move.otherBand(on: page, image: image) {
                alternate = other
                return "change_band"
            }
            return yieldRoute("stationary", view: view, step: step, paths: stationary)
        }
        stationary.removeAll()
        if let earlier = recent.dropLast().last(where: { view.matches($0) }) {
            return yieldRoute("revisited", view: view, step: step, paths: [path], earlier: earlier.id)
        }
        return nil
    }

    func pause(_ reason: String, page: TaskPage, image: TaskVision, step: TaskStep) {
        let view = View(id: page.frame.observation, image: image, labels: page.labels)
        _ = yieldRoute(reason, view: view, step: step, paths: stationary)
    }

    func offerList(_ page: TaskPage, image: TaskVision, step: TaskStep) {
        let view = View(id: page.frame.observation, image: image, labels: page.labels)
        guard view.rows.keys.contains(where: { $0.count >= 4 }) else { return }
        _ = yieldRoute("list_preview", view: view, step: step, paths: [])
    }

    private func yieldRoute(_ reason: String, view: View, step: TaskStep,
                            paths: [TaskReply], earlier: String? = nil) -> String {
        var event: TaskReply = ["reason": reason, "observation": view.id, "attempts": paths, "seeking": step.value]
        event["earlierView"] = earlier
        feedback = event
        events.append(event)
        return reason
    }
}

extension TaskScroll {
    /// Start in a different vertical band. This can leave a pinned strip,
    /// carousel or embedded pane without guessing its app-specific geometry.
    func otherBand(on page: TaskPage, image: TaskVision) -> CGPoint? {
        let bounds = page.frame.bounds
        let boxes = image.lines.map { $0.box.insetBy(dx: -3, dy: -4) }
        var fallback: CGPoint?
        for fraction in [CGFloat(0.49), 0.42, 0.55, 0.35] {
            let row = bounds.height * (upward ? fraction : 1 - fraction)
            guard abs(start.y - row) >= bounds.height * 0.13 else { continue }
            for column in [CGFloat(0.34), 0.66, 0.5, 0.76, 0.24] {
                let point = CGPoint(x: bounds.width * column, y: row)
                guard page.frame.bounds.contains(point) else { continue }
                if !boxes.contains(where: { $0.contains(point) }) { return point }
                fallback = fallback ?? point
            }
        }
        return fallback
    }
}

extension TaskExecution {
    /// A segment may yield to its planner with an unconsumed step. Keep
    /// the exact goal, list evidence and any queued work for that review.
    func inspectRoute(_ browse: TaskBrowseProgress, step: TaskStep, page: TaskPage,
                      image: TaskVision, index: Int) -> Bool {
        guard index > 0 else { return false }
        let signal = browse.arrival(page, image: image, step: step, canContinue: index < step.limit)
        if let signal, let last = trace.lastIndex(where: { $0["op"] as? String == "swipe" }) {
            trace[last]["navigation"] = signal
        }
        if signal == nil, memory.items?.active == 0, step.kind == .read, step.minimum == 1, !step.section {
            browse.offerList(page, image: image, step: step)
        }
        guard browse.feedback != nil else { return false }
        if step.kind == .find { memory.collect(page, vision: image, terms: [step.text]) }
        controller?.preserve(page, anchor: true)
        return true
    }
}

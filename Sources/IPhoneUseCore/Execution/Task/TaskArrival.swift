import Foundation
import IPhoneUseRunnerSupport

/// A sampling hint, never a test of whether a step or a task succeeded.
/// The middle of a placeholder has flat fills or long bars. Text and
/// pictures usually have several short runs on at least one scan line.
struct TaskArrival {
    let screen: ScreenRect
    let choosing: Bool

    static let width = 72
    static let height = 120

    // The time windows only bound optional sampling. Ready content is
    // returned immediately, including an isolated message in the body.
    static let sampleWindow = 2.2
    static let publicationWindow = sampleWindow + 0.5

    enum Hint { case ready, blank, drawing }

    static func followNative<Value>(_ first: Value, hint: (Value) -> Hint,
                                    check: () throws -> Void, preview: (Value) throws -> Value?,
                                    native: () throws -> Value) throws -> Value {
        var current = first
        let state = hint(first)
        if state != .ready {
            try check()
            if let fresh = try? preview(first) {
                current = fresh
            } else if state == .blank {
                // Only a blank can justify another native capture. Retain a
                // partially drawn picture when the video source is absent.
                try check()
                if let fallback = try? native() { current = fallback }
                try check()
                if hint(current) != .ready, let fresh = try? preview(current) { current = fresh }
            }
        }
        try check()
        return current
    }

    static func awaitingBody(_ body: Data) -> Bool {
        hint(body, choosing: false) == .blank
    }

    static func hint(_ body: Data, choosing: Bool) -> Hint {
        guard body.count == 3 * width * height else { return .ready }
        return body.withUnsafeBytes { (rgb: UnsafeRawBufferPointer) in
            var first: Int?, last = 0, middle = false, split = false
            var strongest = 0, flatRows = 0, gap = 0
            for row in (height / 20)..<(height - height / 20) {
                let (edges, peak) = scanLine(rgb, row: row)
                strongest = max(strongest, peak)
                if first != nil {
                    flatRows = peak < 12 ? flatRows + 1 : 0
                    gap = max(gap, flatRows)
                }
                if edges >= 8 {
                    if first == nil { first = row }
                    last = row
                    middle = middle || (height / 4..<(3 * height / 4)).contains(row)
                    split = split || gap >= height / 4
                }
                if first != nil && strongest >= 128 { return .ready }
            }
            guard let first else { return .blank }
            if choosing {
                // Faint edge controls or text around a large placeholder.
                return split || (!middle && strongest < 32) ? .drawing : .ready
            }
            // Several faded lines above a flat body can still be painting
            // when the first reading gesture would start. Follow video only.
            return last - first >= height / 8 && flatRows >= height / 3 ? .drawing : .ready
        }
    }

    private static func scanLine(_ rgb: UnsafeRawBufferPointer, row: Int) -> (edges: Int, peak: Int) {
        var edges = 0, peak = 0
        for col in 1..<width {
            let offset = 3 * (row * width + col)
            var difference = 0
            for channel in 0..<3 {
                let index = offset + channel
                difference = max(difference, abs(Int(rgb[index]) - Int(rgb[index - 3])))
            }
            peak = max(peak, difference)
            if difference >= 12 { edges += 1 }
        }
        return (edges, peak)
    }

    static func showsKeyboard(_ frame: CapturedObservation) -> Bool {
        let context = frame.metadata["screenContext"] as? TaskReply
        return (context?["keyboardCount"] as? Int ?? 0) > 0
    }

    func hint(_ frame: CapturedObservation) -> Hint {
        if Self.showsKeyboard(frame) { return .ready }
        guard let image = try? frame.decodedInputImage ?? ScreenImage(png: frame.screenshot),
              let body = try? TaskVision.bodySample(image, screen: screen) else { return .ready }
        return Self.hint(body, choosing: choosing)
    }

    /// Each source call waits for a newer video frame. A partially drawn
    /// image uses at most one first-frame window, even across a long animation.
    /// On a quiet stream or miss keep the latest picture for publication.
    static func latest<Value>(_ first: Value, until deadline: Double,
                              hint: (Value) -> Hint, check: () throws -> Void,
                              next: (Double) throws -> Value) throws -> Value {
        var view = first
        var end = deadline
        while ProcessInfo.processInfo.systemUptime < end {
            let state = hint(view)
            if state == .ready { break }
            if state == .drawing {
                end = min(end, ProcessInfo.processInfo.systemUptime + TaskNavigationFallback.firstFrameBudget)
            }
            try check()
            do {
                view = try next(end)
            } catch {
                break
            }
        }
        try check()
        return view
    }
}

extension PreparedPreviewFrame {
    func updatedBody(_ first: CapturedObservation, binding: PreviewObservationBinding, for arrival: TaskArrival,
                     deadline: Double, check: () throws -> Void) throws -> CapturedObservation {
        // No timers on a populated screen. The optional window never
        // extends the enclosing capture deadline.
        let end = min(deadline, ProcessInfo.processInfo.systemUptime + TaskArrival.sampleWindow)
        return try TaskArrival.latest(first, until: end, hint: arrival.hint, check: check, next: {
            try observationFrame(binding, deadline: $0)
        })
    }
}

extension TaskPage {
    var readingSurfaceAvailable: Bool {
        !frame.interrupted && frame.applicationSheet != true && !frame.hasKeys && frame.visualReview != true
    }

    /// Use evidence already to hand. In particular, keep a short line
    /// announcing an empty result, even on an otherwise plain background.
    var awaitingBody: Bool {
        let image = availableVision
        let height = frame.screen.height
        let text = labels + (image?.lines ?? [])
        if text.contains(where: {
            $0.box.midY > height * 0.17 && $0.box.midY < height * 0.83 &&
                $0.box.height < height * 0.25 && !$0.key.isEmpty
        }) { return false }
        if let image { return TaskArrival.awaitingBody(image.body) }
        guard let pixels = try? ScreenImage(png: png()),
              let body = try? TaskVision.bodySample(pixels, screen: frame.screen) else { return false }
        return TaskArrival.awaitingBody(body)
    }
}

extension TaskExecution {
    /// The completed tap is already out of the queue. Updating the view
    /// cannot repeat it. Keep any explicit continuation ahead of defaults.
    func afterNavigation(_ step: TaskStep, to receipt: TaskPage,
                         controller: TaskController) throws -> TaskPage {
        guard controller.standalone, controller.entry == .delegated, !lastInputUnresolved else { return receipt }
        if pending.isEmpty, controller.review?.outcome != .replan,
           let inherited = memory.items?.readingAfterEntry(step) {
            pending.append(inherited)
            if let index = completed.indices.last { completed[index]["continuation"] = "entry_read" }
        }
        let reading = pending.first?.kind == .read || pending.first?.kind == .locate
        guard receipt.readingSurfaceAvailable, pending.isEmpty || reading else { return receipt }
        var landing = receipt
        let updating = receipt.awaitingBody
        if updating {
            // Retain any early heading separately. An update supplies pixels
            // for reading or a live observation for the next navigation.
            if !receipt.labels.isEmpty {
                memory.collect(receipt, vision: receipt.availableVision, terms: [])
            }
            landing = try planningView(after: receipt, for: reading ? .openingBody : .decision)
            landing.bodyUpdated = true
            if let index = completed.indices.last { completed[index]["observation"] = landing.frame.observation }
            if let index = trace.indices.last { trace[index]["purpose"] = "opening_body" }
        }
        return landing
    }
}

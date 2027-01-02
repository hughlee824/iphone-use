import Foundation
import IPhoneUseRunnerSupport

/// Per-thread question memory. No executable steps, references or answers
/// are cached. A new observation number is not progress. New evidence,
/// different controls, typed text and completed work are.
struct TaskReviewMemory {
    struct Progress: Equatable {
        let completed: Int
        let edits: Set<String>
        let issued: Set<String>
        let evidence: Set<String>
        let readOnly: Bool
    }

    private var progress: Progress?
    private var views: [View: Data] = [:]

    private struct View: Hashable {
        let digest: Data
        let display: String
        let bundle: String?
        let keyboard: Bool
        let visual: Bool
        let controls: Set<Control>
        let titles: [String]
        let fields: [[Data]]

        init(_ frame: TaskFrame) {
            digest = frame.digest
            display = frame.display
            bundle = frame.bundle
            keyboard = frame.hasKeys
            visual = frame.visual
            controls = Set(frame.elements.map(Control.init))
            titles = frame.navigationTitles ?? []
            fields = (frame.textRows ?? []).map { $0.fields.map { Data($0.text.utf8) } }
        }

        func sameControls(as other: View) -> Bool {
            !keyboard && !visual && !controls.isEmpty && keyboard == other.keyboard && visual == other.visual
                && display == other.display && bundle == other.bundle && controls == other.controls
                && titles == other.titles && fields == other.fields
        }
    }

    private struct Control: Hashable {
        let role: String
        let label: String
        let value: String?
        let identifier: String
        let focused: Bool
        let disabled: Bool
        let box: CGRect

        init(_ element: TaskElement) {
            role = element.role
            label = element.label
            value = element.value
            identifier = element.identifier
            focused = element.focused
            disabled = element.disabled
            box = CGRect(x: element.box.minX.rounded(), y: element.box.minY.rounded(),
                         width: element.box.width.rounded(), height: element.box.height.rounded())
        }
    }

    mutating func register(_ page: TaskPage, progress next: Progress) -> Bool {
        if progress != next {
            views.removeAll()
            progress = next
        }
        let view = View(page.frame)
        if views[view] != nil { return false }
        // These samples compare controls across reviews. Their lifetime is
        // independent of the unsent planner images.
        let pixels = view.keyboard || view.visual || view.controls.isEmpty ? Data() : Self.sample(page)
        for (prior, old) in views where !pixels.isEmpty && view.sameControls(as: prior) {
            if old.count == pixels.count && !zip(old, pixels).contains(where: { abs(Int($0) - Int($1)) > 21 }) {
                return false
            }
        }
        views[view] = pixels
        return true
    }

    /// Omit an incidental control picture only. Preserve its own AX,
    /// receipt, and evidence ID. Never alias citations across distinct images.
    static func redundantPicture(_ page: TaskPage, after review: TaskPage) -> Bool {
        let current = page.frame, prior = review.frame
        guard current.display == prior.display, current.screen.matches(prior.screen),
              !current.hasKeys, !prior.hasKeys else { return false }
        if current.digest == prior.digest { return true }
        let before = sample(review)
        let after = sample(page)
        // A new label or changed control should keep the picture. Treat
        // only small per-channel differences throughout as compression noise.
        return !before.isEmpty && before.count == after.count &&
            !zip(before, after).contains { abs(Int($0) - Int($1)) > 25 }
    }

    /// A video frame and a PNG can differ by compression noise. Use this
    /// for planner history only. It cannot authorize input, identify a
    /// citation, supply OCR or replace a current screenshot.
    private static func sample(_ page: TaskPage) -> Data {
        let screen = page.frame.screen
        guard let data = try? page.png(), data.count > 8, let image = try? ScreenImage(png: data),
              (try? image.validateMapping(to: screen)) != nil else { return Data() }
        let rect = screen.cgRect.insetBy(dx: 0, dy: screen.height * 0.045)
        return (try? image.rgb(rect: ScreenRect(rect), screen: screen, columns: 128, rows: 256)) ?? Data()
    }
}

extension TaskExecution {
    /// The image and AX can stay identical when a lookup failed or a
    /// requested refresh finished. That outcome is new information. Only
    /// the thread can decide whether to finish or use a different route.
    func recordView(_ page: TaskPage, controller: TaskController) {
        guard controller.entry == .delegated else { return }
        let completedWork = completed.filter { ($0["step"] as? TaskReply)?["op"] as? String != "refresh" }
        let progress = TaskReviewMemory.Progress(completed: completedWork.count, edits: Set(controller.edits.keys),
            issued: controller.issued, evidence: memory.hits, readOnly: lastInputUnresolved)
        controller.sameView = !controller.reviews.register(page, progress: progress)
    }
}

import Foundation

extension TaskPage {
    var hasKeyboardEvidence: Bool { frame.hasKeys || searchKey }

    /// The responder is optional evidence. A search keyboard is itself a path
    /// to the current input session, including when AX returns conflicting bars.
    var searchEditorHint: TaskElement? {
        let focused = frame.elements.first { $0.isEditor && $0.focused }
        if enteredSearchBar { return focused ?? (try? searchField()) }
        return (try? searchField()) ?? focused
    }

    /// Custom bars often expose only a wide value and separate action buttons.
    /// Prefer the editable part of the row over a trailing submit button.
    func searchSurfaceTarget(alongside actions: [TaskElement]) -> TaskTarget? {
        let screen = frame.bounds
        let boxes = frame.elements.filter {
            ["unknown", "text", "static_text"].contains($0.role) && screen.contains($0.center)
                && $0.box.width > screen.width * 0.28 && $0.box.width > $0.box.height * 2
                && ($0.center.y < screen.height * 0.25 || $0.center.y > screen.height * 0.75)
        }
        let bars = boxes.filter { box in
            if box.role == "unknown", TaskTarget.isSearch(box.value ?? "") || TaskTarget.isSearch(box.label) {
                return true
            }
            guard actions.contains(where: {
                $0.box.minX >= box.box.maxX - 3 && abs($0.center.y - box.center.y) <= 12
            }) else { return false }
            return frame.elements.contains { other in
                other.role == "button" && other.box.maxX <= box.box.minX + 3 &&
                    abs(other.center.y - box.center.y) <= 12 &&
                    TaskTarget.searchVerbs.contains(where: TaskString.key(other.label).contains)
            }
        }
        return try? TaskTarget.one(bars.map { TaskTarget(point: $0.center, source: "search_bar", label: $0.label) })
    }
}

/// A previous miss can break a tie on a similar surface. It cannot disqualify
/// a single candidate or affect a model's explicit point/select.
struct SearchEntryHistory {
    private struct Miss {
        let display: String
        let bundle: String?
        let context: [String]
        let point: CGPoint
        let label: String
    }

    private var misses: [Miss] = []
    private(set) var lastEffect: TaskReply?

    private static func context(_ frame: TaskFrame) -> [String] {
        if let titles = frame.navigationTitles, !titles.isEmpty { return titles }
        return frame.elements.lazy.map(\.label).filter { !$0.isEmpty && !TaskTarget.isSearch($0) }
            .prefix(4).map(TaskString.key)
    }

    func ranked(_ targets: [TaskTarget], on frame: TaskFrame) -> [TaskTarget] {
        guard targets.count > 1, !misses.isEmpty else { return targets }
        let context = Self.context(frame)
        let alternatives = targets.filter { target in
            !misses.contains {
                $0.display == frame.display && $0.bundle == frame.bundle && $0.context == context &&
                    abs($0.point.x - target.point.x) < 12 && abs($0.point.y - target.point.y) < 12 &&
                    (TaskString.key($0.label) == TaskString.key(target.label) ||
                        TaskTarget.isSearch($0.label) && TaskTarget.isSearch(target.label))
            }
        }
        return alternatives.isEmpty ? targets : alternatives
    }

    mutating func record(_ target: TaskTarget, from page: TaskPage, to next: TaskPage) {
        let opened = next.hasKeyboardEvidence || (try? next.searchField()) != nil
        let moved = page.frame.digest != next.frame.digest
        if !opened, target.source != "search_bar" {
            misses.append(Miss(display: page.frame.display, bundle: page.frame.bundle,
                               context: Self.context(page.frame), point: target.point, label: target.label))
        }
        next.enteredSearchBar = target.source == "search_bar" || (next.frame.hasKeys && !page.frame.hasKeys)
            || (target.source == "input_goal" && next.hasKeyboardEvidence)
        lastEffect = ["from": page.frame.observation, "to": next.frame.observation, "label": target.label,
                      "keyboardOrEditor": opened, "screenChanged": moved]
    }
}

extension TaskExecution {
    func inputState(on page: TaskPage) -> TaskReply? {
        let recent = attempts.last
        let search = recent?["op"] as? String == "query"
        let keyboardStep = ["type", "press"].contains(recent?["op"] as? String ?? "")
        guard search || keyboardStep || page.hasKeyboardEvidence || searchEntries.lastEffect != nil else { return nil }
        let field = page.searchEditorHint
        var info: TaskReply = ["keyboardVisible": page.hasKeyboardEvidence,
                               "editorRole": field?.role ?? "unknown"]
        if page.searchKey { info["keyboardAction"] = "search" }
        info["lastEntry"] = searchEntries.lastEffect
        if search || keyboardStep, let index = recent?["firstTraceIndex"] as? Int,
           let count = recent?["traceCount"] as? Int {
            // A single correction can contain an edit followed by Return.
            // Report both together, without attributing an earlier turn's keys.
            var start = index
            if recent?["op"] as? String == "press", let edit = attempts.dropLast().last,
               edit["op"] as? String == "type", edit["plannerTurn"] as? Int == recent?["plannerTurn"] as? Int {
                start = edit["firstTraceIndex"] as? Int ?? index
            }
            let records = trace[start..<(index + count)]
            for operation in ["type", "press"] {
                let commands = records.filter { $0["op"] as? String == operation }
                info[operation + "Requested"] = !commands.isEmpty
                info[operation + "ReportedSent"] = commands.contains { $0["transportStatus"] as? String == "sent" }
            }
            info["submissionReleased"] = records.contains { $0["progress"] as? String == "search_submitted" }
            info["key"] = recent?["key"]
        }
        return info
    }
}

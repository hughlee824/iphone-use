import Foundation

/// Conditions for the first segment on a newly created Standard connection.
/// Neither a previous session nor an archived device observation is sufficient.
struct TaskStart {
    let fromHome: Bool
    let scopeTitle: String?
    let idleSearch: Bool

    init(removing options: inout TaskReply) throws {
        let home = options.removeValue(forKey: "fromHome")
        let title = options.removeValue(forKey: "scopeTitle")
        let idle = options.removeValue(forKey: "idleSearch")
        guard home == nil || isJSONBool(home), idle == nil || isJSONBool(idle),
              title == nil || TaskPlan.text(title) != nil else { throw TaskPlan.invalid }
        fromHome = home as? Bool ?? false
        scopeTitle = title as? String
        idleSearch = idle as? Bool ?? false
    }

    static let origin = IPhoneUseError(
        "task_initial_screen", "Cannot confirm the requested starting screen. No application was opened.")
    static let destination = IPhoneUseError(
        "task_initial_context", "Confirm the requested destination, scope and search state before continuing.")

    func verifyOrigin(_ page: TaskPage) throws {
        guard fromHome else { return }
        let frame = page.frame
        guard !frame.visual, !frame.interrupted, frame.bundle != nil || frame.hasScreen() else { throw Self.origin }
        _ = try page.png()
        // SpringBoard also owns the lock screen, switcher and system panels.
        // Recognize the launcher on the pixels even when there are no matching AX icons.
        let nativeHome = frame.bundle == "com.apple.springboard" && frame.homeSource == true
        guard nativeHome || frame.hasScreen(for: "com.apple.springboard"), !frame.hasKeys else { throw Self.origin }
        if frame.launcherVisible == true { return }
        func launcher(_ view: TaskVision) -> Bool {
            view.showsLauncher(width: frame.bounds.width) || (nativeHome && !frame.partial && frame.stable
                && view.textAvailable && !view.possiblePrompt && Self.hasIconGrid(frame, matching: view.lines))
        }
        if let quick = page.quickCaptions(wait: 0.45) {
            guard !quick.possiblePrompt else { throw Self.origin }
            if launcher(quick) { return }
        }
        guard try launcher(page.vision(wait: 4.5)) else { throw Self.origin }
    }

    private static func hasIconGrid(_ frame: TaskFrame, matching lines: [TaskLine]) -> Bool {
        let icons = frame.elements.filter { item in
            let box = item.box
            return ["group", "icon", "button"].contains(item.role) && !item.disabled && !item.label.isEmpty
                && frame.bounds.contains(box) && box.width > 24 && box.height > 24
                && box.width < frame.bounds.width / 3 && box.height < frame.bounds.height / 4
        }
        let matches = icons.filter { icon in
            lines.contains { line in
                guard line.key.count >= 2, line.confidence >= 0.4,
                      icon.box.insetBy(dx: -6, dy: -6).contains(CGPoint(x: line.box.midX, y: line.box.midY))
                else { return false }
                return TaskString.title(icon.label, matches: line.text)
            }
        }
        return matches.contains { first in
            matches.contains { other in
                first.label != other.label && !first.box.intersects(other.box) &&
                    abs(first.box.midX - other.box.midX) > frame.bounds.width * 0.12
            }
        }
    }

    // An inspection returns the current screen without granting any input.
    // A keyboard alone doesn't tell us that the user is searching.
    static func idle(on page: TaskPage, inspectionOnly: Bool) -> Bool {
        let frame = page.frame
        guard frame.searchHint?.value == nil, !frame.elements.contains(where: {
            $0.isSearch && ($0.focused || $0.state == "nonempty")
        }) else { return false }
        if frame.partial {
            guard !frame.hasKeys, let image = try? page.vision(), !image.possiblePrompt else { return false }
            return image.lines.contains { $0.searchPrompt(in: frame.bounds, includeHint: frame.hasScreen()) }
        }
        guard frame.hasKeys else { return true }
        guard inspectionOnly, !page.searchKey, frame.searchHint == nil,
              !frame.elements.contains(where: \.isSearch) else { return false }
        let focused = frame.elements.filter(\.focused)
        guard focused.count == 1, let editor = focused.first, editor.isEditor, !editor.disabled,
              editor.identity != nil, frame.bounds.contains(editor.center),
              editor.state == "empty", editor.value == "" else { return false }
        // Include fields identified by an adjacent search control. An
        // ambiguous match is not proof of an unrelated editor either.
        do {
            return try page.searchField() == nil
        } catch {
            return false
        }
    }

    func verifyDestination(_ page: TaskPage, inspectionOnly: Bool = false) throws {
        guard idleSearch || scopeTitle != nil else { return }
        let frame = page.frame
        guard !frame.interrupted, !frame.visual, frame.bundle != nil || frame.hasScreen() else {
            throw Self.destination
        }
        if idleSearch && !Self.idle(on: page, inspectionOnly: inspectionOnly) { throw Self.destination }
        // Both continuous callers have the screenshot. Optional OCR and prompt
        // heuristics cannot establish or veto a caller's unstated condition.
        if page.continuous || frame.hasScreen(), scopeTitle == nil {
            _ = try page.png()
            return
        }
        // A complete native view can establish the destination on its own.
        // Keep the screenshot bound to this observation. A requested title,
        // a possible prompt or missing native content still needs the image.
        if scopeTitle == nil, !frame.partial, !page.labels.isEmpty,
           !TaskVision.possiblePrompt(in: page.labels) {
            _ = try page.png()
            guard page.availableVision?.possiblePrompt != true else { throw Self.destination }
            return
        }
        let image = try page.vision(wait: 4.5)
        guard image.textAvailable, !image.possiblePrompt else { throw Self.destination }
        if let scopeTitle {
            guard page.matchesScopeTitle(scopeTitle, lines: image.lines) else { throw Self.destination }
        }
    }
}

extension TaskPage {
    func matchesScopeTitle(_ title: String, lines: [TaskLine]) -> Bool {
        let key = TaskString.key(title)
        let height = frame.bounds.height
        let labels = frame.elements.filter {
            !$0.disabled && !$0.isEditor && !$0.changesState && $0.box.midY < height * 0.18
                && $0.box.midY > 20 && $0.box.height <= height * 0.12
                && TaskString.title($0.label, matches: title)
        }
        return lines.contains { line in
            guard line.key == key, line.confidence >= 0.5 else { return false }
            if frame.hasScreen() || (frame.partial && labels.isEmpty) {
                return line.box.midY > 20 && line.box.midY < height * 0.18 && line.box.height < height * 0.12
            }
            return labels.contains { $0.box.insetBy(dx: -6, dy: -6).contains(
                CGPoint(x: line.box.midX, y: line.box.midY)) }
        }
    }
}

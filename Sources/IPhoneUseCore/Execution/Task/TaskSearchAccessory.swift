import Foundation
import IPhoneUseRunnerSupport

/// Some apps expose a custom editor and separate accessories without confirming
/// their visibility. These are current layout cues, never AX input references.
struct TaskSearchAccessory: Codable {
    let field: ScreenRect
    let value: String?
    let clear: ScreenRect?
    var responder: TaskElement?
    var submit: ScreenRect?
    // The system keyboard's return action and candidates are projected
    // separately from the app's own suggestion captions.
    var suggestions: [TaskSuggestion]?
    enum Toolbar: String, Codable { case visual, readback }
    var toolbar: Toolbar?

    static func project(_ nodes: [AXNode], screen: CGRect, allowSuggestions: Bool = false) -> Self? {
        guard let editor = AXNode.keyboardFocus(in: nodes), ["text_view", "text_field"].contains(editor.role),
              let field = usable(editor), screen.contains(field), field.midY < screen.height * 0.28,
              field.width > screen.width * 0.28, field.height <= 72 else { return nil }
        let keys = nodes.filter { $0.role == "key" && $0.attributes["visible"] as? Bool == true }
        let hasReturn = keys.contains { TaskTarget.isSearch($0.label) }
        guard hasReturn || (allowSuggestions && (keys.count >= 3 || keys.isEmpty)),
              !keys.contains(where: { ["send", "post", "发送", "傳送"].contains(TaskString.key($0.label)) }) else {
            return nil
        }
        var adjacent = [CGRect]()
        var submit = [CGRect]()
        for node in nodes where node.role == "button" {
            guard let box = usable(node), screen.contains(box), abs(box.midY - field.midY) <= 10 else { continue }
            if TaskTarget.isSearch(node.label), box.minX >= field.maxX - 3, box.width <= 110 {
                if !submit.contains(box) { submit.append(box) }
            }
            if !TaskTarget.sensitive(node.label) && box.midX > field.maxX - 25 && box.midX < field.maxX + 30
                && (14...48).contains(box.width) && (14...48).contains(box.height) && !adjacent.contains(box) {
                adjacent.append(box)
            }
        }
        guard submit.count == 1 else { return nil }
        let responder = Self.field(editor, nodes: nodes, rect: field)
        guard hasReturn || responder != nil else { return nil }
        let toolbar = hasReturn ? nil :
            alternative(nodes, keys: keys, editor: editor, button: submit[0], screen: screen)
        // A cleared editor can stay focused while the hardware keyboard hides the software keys.
        if keys.isEmpty && toolbar != .readback { return nil }
        let cues = hasReturn ? nil : TaskSuggestion.project(nodes, editor: editor, field: field, screen: screen)
        return Self(field: ScreenRect(field), value: editor.value as? String,
                    clear: adjacent.count == 1 ? ScreenRect(adjacent[0]) : nil,
                    responder: responder, submit: ScreenRect(submit[0]), suggestions: cues, toolbar: toolbar)
    }

    private static func usable(_ node: AXNode) -> CGRect? {
        guard node.enabled != false, node.attributes["visible"] as? Bool != false,
              node.attributes["hidden"] as? Bool != true, node.attributes["externalProcessReference"] as? Bool != true,
              node.attributes["attributeSource"] as? String == "axp-native-snapshot" else { return nil }
        return NativeTextResponder.rect(node)
    }

    /// Match both diagonals of a clear glyph against its four side lobes.
    /// An arbitrary unlabeled button or a voice/dictation icon is insufficient.
    static func hasCross(_ image: ScreenImage, box: ScreenRect, screen: ScreenRect) throws -> Bool {
        guard screen.cgRect.contains(box.cgRect) else { return false }
        // The AX hit area often includes generous padding around the visible glyph.
        for padding in [0.0, 0.125, 0.25, 0.32] {
            let inset = box.cgRect.insetBy(dx: box.width * padding, dy: box.height * padding)
            let bytes = try image.rgb(rect: ScreenRect(inset), screen: screen, columns: 33, rows: 33)
            if hasCross(bytes) { return true }
        }
        return false
    }

    static func hasCross(_ rgb: Data) -> Bool {
        guard rgb.count == 33 * 33 * 3 else { return false }
        func intensity(_ column: Int, _ row: Int) -> Int {
            let base = (row * 33 + column) * 3
            return (Int(rgb[base]) + 2 * Int(rgb[base + 1]) + Int(rgb[base + 2])) / 4
        }
        for column in 10...22 {
            for row in 10...22 where crossAt(column, row, intensity: intensity) { return true }
        }
        return false
    }

    private static func crossAt(_ column: Int, _ row: Int, intensity: (Int, Int) -> Int) -> Bool {
        let center = intensity(column, row)
        var votes = 0
        for radius in 2...7 {
            let sides = [intensity(column + radius, row), intensity(column - radius, row),
                         intensity(column, row + radius), intensity(column, row - radius)]
            let base = sides.reduce(0, +) / 4
            // Faint toolbar glyphs lose contrast in the video preview. Require
            // locally uniform sides and both diagonals at the same polarity.
            let contrast = abs(base - center)
            guard contrast >= 18, sides.allSatisfy({ abs($0 - base) < min(40, contrast / 2) }) else { continue }
            // Allow antialiasing and a half-pixel displacement of the stroke.
            let polarity = center > base ? 1 : -1
            var arms = 0
            for deltaX in [-radius, radius] {
                for deltaY in [-radius, radius] {
                    let value = (-1...1).map { intensity(column + deltaX + $0, row + deltaY) }
                    if value.contains(where: { ($0 - base) * polarity > min(38, contrast * 3 / 5) }) { arms += 1 }
                }
            }
            if arms == 4 { votes += 1 }
        }
        return votes >= 2
    }
}

extension TaskController {
    // Remember only requested terms, never rows, coordinates or references.
    // A prior match can inform whether to reveal suggestions. Only the new
    // view can supply a suggestion for the next tap.
    func rememberSuggestions(on page: TaskPage, remaining: ArraySlice<TaskStep>) {
        guard entry == .delegated, !criteria.literalInput, let hint = page.frame.searchHint,
              hint.suggestions != nil, hint.responder?.value == "" else { return }
        for step in remaining.prefix(while: { $0.kind == .query })
            where (try? page.visibleSuggestion(step, hint: hint)) != nil {
            suggestedQueries.insert(step.text)
        }
    }
}

extension TaskExecution {
    func revealSuggestion(_ step: TaskStep, field: TaskElement?, on page: TaskPage) throws -> TaskPage? {
        guard let hint = page.frame.searchHint, hint.value != nil, step.before != nil,
              hint.suggestions != nil || field?.focused != true || field?.state != "nonempty" else { return nil }
        let replace = controller?.entry == .delegated && hint.toolbar == .visual
            && field?.state == "nonempty" && field?.value == step.before && submitted == step.before
        if replace, controller?.suggestedQueries.contains(step.text) != true { return nil }
        guard let target = try clearTarget(step, on: page) else {
            if replace { return nil }
            throw TaskPage.noSearch
        }
        let updated = try tap(target, on: page)
        guard let now = updated.frame.searchHint, now.field.matches(hint.field), now.value?.isEmpty != false,
              try !updated.vision().lines.contains(where: {
                  $0.key == TaskString.key(target.label)
                      && now.field.cgRect.contains(CGPoint(x: $0.box.midX, y: $0.box.midY))
              }) else {
            throw IPhoneUseError("task_query_unconfirmed", "Inspect the search editor. Do not clear again.")
        }
        lastInputUnresolved = false
        submitted = nil
        return updated
    }

    private func clearTarget(_ step: TaskStep, on page: TaskPage) throws -> TaskTarget? {
        guard let prior = step.before, submitted == prior, prior != step.text, step.submit,
              let hint = page.frame.searchHint, let button = hint.clear,
              try page.ownsSearchValue(prior, hint: hint) else { return nil }
        let point = CGPoint(x: button.cgRect.midX, y: button.cgRect.midY)
        guard page.clear(point), try TaskSearchAccessory.hasCross(ScreenImage(png: page.png()), box: button,
                                                                  screen: page.frame.screen) else { return nil }
        return TaskTarget(point: point, source: "clear_glyph", label: prior)
    }
}

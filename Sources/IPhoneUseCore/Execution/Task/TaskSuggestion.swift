import Foundation
import IPhoneUseRunnerSupport
import Vision

/// Located app captions. Hidden, unlocated and external nodes cannot
/// supply a target, including during a keyboard composition.
struct TaskSuggestion: Codable {
    let text: String
    let box: ScreenRect

    static func project(_ nodes: [AXNode], editor: AXNode, field: CGRect, screen: CGRect) -> [Self] {
        guard let process = editor.nativeProcessID else { return [] }
        return nodes.compactMap { item -> Self? in
            guard ["text", "static_text"].contains(item.role), item.enabled != false,
                  item.attributes["visible"] as? Bool != false, item.attributes["hidden"] as? Bool != true,
                  item.confirmedLocalProcessID == process,
                  item.attributes["candidateVisibilityUnknown"] as? Bool != true,
                  item.attributes["attributeSource"] as? String == "axp-native-snapshot",
                  !item.label.isEmpty, item.label.count <= 200,
                  let box = NativeTextResponder.rect(item), !box.isEmpty, screen.contains(box),
                  box.minY > field.maxY, box.height < 0.13 * screen.height else { return nil }
            return Self(text: item.label, box: ScreenRect(box))
        }
    }
}

extension TaskPage {
    func showsSearchBar(_ hint: TaskSearchAccessory) throws -> Bool {
        guard frame.hasKeys || hint.toolbar == .readback, let button = hint.submit?.cgRect, let editor = hint.responder,
              editor.focused, editor.identity != nil, hint.field.matches(editor.rect) else { return false }
        if verifiedSearchButton == button { return true }
        if frame.elements.contains(where: {
            $0.role == "button" && !$0.disabled && TaskTarget.isSearch($0.label) &&
                button.contains($0.center) && clear($0.center, except: $0.ref)
        }) { return true }
        guard try hasSearchTitle(button) else { return false }
        verifiedSearchButton = button
        return true
    }

    private func hasSearchTitle(_ button: CGRect) throws -> Bool {
        let titles = try vision().lines.filter { line in
            line.confidence >= 0.5 && button.insetBy(dx: -3, dy: -3)
                .contains(CGPoint(x: line.box.midX, y: line.box.midY))
        }
        guard titles.count <= 1 else { return false }
        if let title = titles.first {
            if TaskTarget.isSearch(title.text) { return true }
            if title.confidence >= 0.65 || TaskTarget.sensitive(title.text) { return false }
        }
        // Full-screen recognition can fuse a short label with the field.
        // Only re-read the independently located AX search button, on this PNG.
        return (try? Self.confirmButton(button, png: png(), screen: frame.screen)) == true
    }

    static func confirmButton(_ button: CGRect, png: Data, screen: ScreenRect) throws -> Bool {
        let image = try ScreenImage(png: png)
        try image.validateMapping(to: screen)
        let box = button.insetBy(dx: -6, dy: -6).intersection(screen.cgRect)
        guard !box.isEmpty, !box.isNull else { return false }
        let scale = CGAffineTransform(scaleX: CGFloat(image.image.width) / screen.width,
                                      y: CGFloat(image.image.height) / screen.height)
        guard let crop = image.image.cropping(to: box.applying(scale).integral) else { return false }
        let request = TaskRecognition.request()
        try VNImageRequestHandler(cgImage: crop).perform([request])
        guard let lines = request.results, lines.count == 1, let title = lines[0].topCandidates(1).first,
              title.confidence >= 0.5 else { return false }
        return TaskTarget.isSearch(title.string)
    }

    func ownsSearchValue(_ prior: String, hint: TaskSearchAccessory) throws -> Bool {
        guard !prior.isEmpty, hint.value?.utf8.elementsEqual(prior.utf8) == true else { return false }
        let lines = try vision().lines.filter {
            hint.field.cgRect.contains(CGPoint(x: $0.box.midX, y: $0.box.midY))
        }
        if lines.contains(where: { $0.key == TaskString.key(prior) }) { return true }
        // A blinking caret can suppress the whole OCR line. A contradictory
        // value is different from a missing line. Never overwrite a conflict.
        guard !lines.contains(where: { $0.confidence >= 0.7 && !$0.key.isEmpty }),
              !frame.partial, let editor = try searchField(), editor.focused, !editor.disabled,
              editor.state == "nonempty", editor.identity != nil, editor.identity == hint.responder?.identity,
              editor.value?.utf8.elementsEqual(prior.utf8) == true else { return false }
        return try showsSearchBar(hint)
    }

    func visibleSuggestion(_ step: TaskStep, hint: TaskSearchAccessory) throws -> TaskTarget? {
        let key = TaskString.key(step.text)
        guard step.submit, !TaskTarget.sensitive(step.text), let candidates = hint.suggestions,
              let existing = hint.responder?.value,
              existing.isEmpty || existing == step.text || existing == step.before,
              let bottom = frame.elements.filter({ $0.role == "key" })
                .map({ $0.box.minY }).min() else { return nil }
        let rows = candidates.filter { TaskString.key($0.text) == key && $0.box.cgRect.maxY < bottom }
        guard !rows.isEmpty else { return nil }
        let native = frame.elements.compactMap { item -> TaskLine? in
            guard ["text", "static_text"].contains(item.role), TaskString.key(item.label) == key,
                  rows.contains(where: { $0.box.cgRect.contains(item.center) }) else { return nil }
            return TaskLine(text: item.label, box: item.box)
        }
        let lines = try native.isEmpty ? vision().lines : native
        let hits = lines.compactMap { line -> TaskTarget? in
            let point = CGPoint(x: line.box.midX, y: line.box.midY)
            guard line.key == key, line.confidence >= 0.7, line.box.minY > hint.field.cgRect.maxY,
                  line.box.maxY < bottom, rows.contains(where: { $0.box.cgRect.contains(point) }),
                  !sponsored(line.box), clear(point) else { return nil }
            return TaskTarget(point: point, source: native.isEmpty ? "ocr_suggestion" : "ax_suggestion",
                              label: line.text)
        }
        guard let hit = try? TaskTarget.one(hits), try showsSearchBar(hint) else { return nil }
        return hit
    }
}

import Foundation

/// Freeze the opening evidence on the executor queue. Only this immutable
/// input, never a live TaskPage or a phone handle, crosses to the planner.
struct TaskOpening {
    let observation: String
    let png: Data
    let text: String

    init(_ page: TaskPage) throws {
        observation = page.frame.observation
        png = try page.png()
        text = page.planningText
    }
}

extension TaskPage {
    /// A live, uniquely bound heading button is usable even if OCR split
    /// its caption. A substring in a list or a message isn't a heading.
    func namedHeading(_ name: String, menu: Bool = false) -> Bool {
        guard !frame.visual, delegated || !frame.partial, !frame.interrupted else { return false }
        let maxY = frame.bounds.height * (menu ? 0.30 : 0.16)
        let matches = frame.elements.filter { item in
            !item.disabled && !item.changesState && !item.isEditor && (delegated || item.identity != nil)
                && item.box.midY > 20 && item.box.midY < maxY && item.box.height < frame.bounds.height * 0.115
                && abs(item.center.x - frame.bounds.midX) < frame.bounds.width * 0.21
                && ["button", "text", "heading", "static_text"].contains(item.role)
                && TaskString.key(item.label) == TaskString.key(name)
        }
        guard let item = matches.first(where: { menu || $0.role == "button" || $0.role == "heading" })
        else { return false }
        if delegated { return true }
        // A title may also be exposed as the label inside the title button.
        // Only its location matters here. The menu resolves its own button.
        return matches.allSatisfy {
            ($0.ref != item.ref || $0.identity == item.identity) && $0.rect.matches(item.rect)
        }
    }

    var planningText: String {
        let compact = result["text"] as? String ?? ""
        return String((compact.components(separatedBy: "\nscreenshot=").first ?? "").prefix(24_000))
    }
}

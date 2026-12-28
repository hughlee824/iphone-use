import Foundation

/// An identifier is a hint for reading the current view. It cannot identify
/// a tap point or authorize an input.
struct TaskReadIdentity: Hashable {
    let term: String
    let identifier: String
    let label: String
    let value: String?

    var evidence: [String: String] {
        var row = ["term": term, "identifier": identifier, "label": label]
        row["value"] = value
        return row
    }

    static func matches(_ page: TaskPage, terms: [String]) -> [Self] {
        let frame = page.frame
        guard !terms.isEmpty, !frame.interrupted, !frame.visual,
              !frame.hasKeys, frame.bundle != nil else { return [] }
        // The projection already excluded hidden, unlocated and offscreen
        // elements. Multiple AX references can describe the same visible row.
        let candidates = frame.elements.filter {
            $0.canReadIdentifier == true && !$0.label.isEmpty && !$0.isEditor
                && !["key", "keyboard", "secure_text_field", "password_field"].contains($0.role)
                && !$0.box.isEmpty && frame.bounds.contains($0.center)
        }
        let grouped = Dictionary(grouping: candidates) { token($0.identifier) }
        var seen = Set<Self>()
        return terms.flatMap { term -> [Self] in
            let key = token(term)
            guard !key.isEmpty, let rows = grouped[key] else { return [] }
            // Preserve conflicting values for review. Reading a list does
            // not require choosing one of the controls in that list.
            return rows.compactMap { item in
                guard !TaskString.contains(item.label, term) else { return nil }
                let hint = Self(term: term, identifier: item.identifier, label: String(item.label.prefix(160)),
                                value: item.value)
                return seen.insert(hint).inserted ? hint : nil
            }
        }
    }

    private static func token(_ value: String) -> String {
        TaskString.key(value).filter { $0.isLetter || $0.isNumber }
    }
}

import Foundation

extension TaskString {
    /// A wrapped caption can have different spacing, punctuation and
    /// trailing decorations in AX and on screen.
    static func caption(_ label: String) -> String {
        key(label).filter { !$0.isWhitespace && !"，。！？…、!?,.·“”".contains($0) }
    }
}

extension TaskPage {
    /// Position can rank matching live captions only when the reviewed
    /// image is unchanged. A hint never supplies a target or control ID.
    func liveCaption(_ text: String, near hint: CGPoint? = nil) throws -> TaskTarget {
        guard !text.isEmpty, navigableTitle(text) else { throw TaskTarget.missing }
        let step = try TaskStep(["op": "choose", "text": text])
        guard let hit = try target(step, resultsOnly: hint != nil, hint: hint) else { throw TaskTarget.missing }
        return hit
    }
}

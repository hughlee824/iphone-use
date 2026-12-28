import Foundation
import IPhoneUseRunnerSupport

/// One upward swipe at a time. A subsequent frame must prove progress even when the label appeared.
struct BatchFind {
    private let container: String
    private let label: String
    private var previous: Viewport?
    private var swipes = 0
    private var stopped = false

    init(container: String, label: String) {
        self.container = container
        self.label = label
    }

    mutating func next(in frame: BatchFrame) throws -> [String: Any]? {
        guard !stopped else { throw Self.stop("The search has already stopped") }
        stopped = true
        guard !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Self.stop("Specify the exact nonempty label to find")
        }
        guard frame.stable else { throw Self.stop("Cannot prove list progress from an unstable screen") }
        let view = try Viewport(frame, reference: container, previous: previous)
        if let previous { try view.verifyProgress(from: previous) }
        if try view.found(label) { return nil }
        guard swipes < 4 else {
            throw IPhoneUseError("batch_find_limit", "Search stopped after four swipes; inspect the latest observation")
        }
        let fields = try view.swipe(reference: frame.observation)
        previous = view
        swipes += 1
        stopped = false
        return fields
    }

    private static func stop(_ reason: String) -> IPhoneUseError {
        IPhoneUseError("batch_find_stopped", reason)
    }
}

private extension BatchFind {
    struct Viewport {
        static let lists: Set<String> = ["table", "collection_view", "scroll_view"]
        static let modal: Set<String> = [
            "alert", "dialog", "sheet", "action_sheet", "popover", "menu", "keyboard", "key"
        ]
        static let rows: Set<String> = ["cell", "table_row", "text"]

        let sequence: Int
        let identity: String
        let bounds: ScreenRect
        let contents: [BatchElement]
        let obstacles: [String: CGRect]
        let anchors: [Anchor]

        init(_ frame: BatchFrame, reference: String, previous: Viewport?) throws {
            let matches = frame.elements.filter { item in
                if let previous { return item.identity == previous.identity }
                return item.ref == reference
            }
            guard matches.count == 1, let list = matches.first, Self.lists.contains(list.role),
                let identity = list.identity, !identity.isEmpty,
                let bounds = list.rect, bounds.valid, frame.screen.valid, frame.screen.cgRect.contains(bounds.cgRect),
                let sequence = Int(frame.observation.dropFirst()), sequence > 0, frame.observation == "o\(sequence)"
            else { throw stop("Cannot bind a single on-screen scroll container to the current observation") }
            self.identity = identity
            self.bounds = bounds
            self.sequence = sequence
            let (contents, obstacles) = try Self.partition(frame.elements, list: list)
            self.contents = contents
            self.obstacles = obstacles
            anchors = Anchor.unique(in: contents, bounds: bounds.cgRect, obstacles: Array(obstacles.values))
        }

        static func partition(
            _ elements: [BatchElement], list: BatchElement
        ) throws -> ([BatchElement], [String: CGRect]) {
            var inside = Set([list.ref])
            var ancestors = Set<String>()
            var parent = list.parent
            for item in elements.reversed() where item.ref == parent {
                ancestors.insert(item.ref)
                parent = item.parent
            }
            var contents: [BatchElement] = []
            var obstacles: [String: CGRect] = [:]
            var seen = Set<String>()
            for item in elements {
                guard seen.insert(item.ref).inserted, item.parent.map(seen.contains) ?? true,
                    item.ref != item.parent, !item.focused, !modal.contains(item.role)
                else { throw stop("The list hierarchy, keyboard or overlay prevents a safe search") }
                if item.ref == list.ref || ancestors.contains(item.ref) { continue }
                if let parent = item.parent, inside.contains(parent) {
                    inside.insert(item.ref)
                    contents.append(item)
                    if rows.contains(item.role) { continue }
                }
                // The projection omits the frame of unexposed structural nodes.
                if item.rect == nil && item.identity == nil && item.label.isEmpty { continue }
                guard let rect = item.rect, rect.valid else {
                    throw stop("Cannot locate a potential obstruction to the list")
                }
                obstacles[item.ref] = rect.cgRect
            }
            return (contents, obstacles)
        }

        func found(_ label: String) throws -> Bool {
            let matches = contents.filter { $0.label == label }
            guard let match = matches.first else { return false }
            // An enclosing UIView is part of its child's presentation. It
            // remains an obstacle for a swipe, as does any overlapping sibling.
            var presentation: Set<String> = [match.ref]
            var parent = match.parent
            for ancestor in contents.reversed() where ancestor.ref == parent {
                if ancestor.role == "group" { presentation.insert(ancestor.ref) }
                parent = ancestor.parent
            }
            guard matches.count == 1, match.identity?.isEmpty == false, !Self.lists.contains(match.role),
                let rect = match.rect, rect.valid, bounds.cgRect.contains(rect.cgRect),
                !obstacles.contains(where: { !presentation.contains($0.key) && $0.value.intersects(rect.cgRect) })
            else { throw stop("The requested label is ambiguous, obscured or not completely visible") }
            return true
        }

        func swipe(reference: String) throws -> [String: Any] {
            let area = bounds.cgRect
            let start = CGPoint(x: area.midX, y: area.minY + area.height * 0.68)
            let end = CGPoint(x: area.midX, y: area.minY + area.height * 0.32)
            let corridor = CGRect(x: area.midX - 32, y: end.y - 32, width: 64, height: start.y - end.y + 64)
            guard area.width >= 128, area.height >= 240, area.contains(corridor),
                !obstacles.values.contains(where: { $0.intersects(corridor) }),
                let first = anchors.first, let last = anchors.last,
                first.rect.maxY <= last.rect.minY, first.rect.midY < area.midY, last.rect.midY > area.midY
            else { throw stop("The list has no clear swipe path with distinct visible rows") }
            // Pause before lift to limit inertia and preserve overlap with the next observation.
            return [
                "reference": reference, "fromX": Double(start.x), "fromY": Double(start.y),
                "toX": Double(end.x), "toY": Double(end.y), "velocity": 1500.0, "holdDuration": 0.10
            ]
        }

        func verifyProgress(from old: Viewport) throws {
            guard sequence > old.sequence, bounds.matches(old.bounds) else {
                throw stop("The observation did not advance or the list moved")
            }
            let prior = Dictionary(grouping: old.anchors, by: \.identity)
            var shared: [Anchor] = []
            var shift: CGFloat?
            for row in anchors {
                guard let matches = prior[row.identity] else { continue }
                let before = matches[0]
                let delta = before.rect.minY - row.rect.minY
                guard matches.count == 1, before.label == row.label, before.value == row.value,
                    delta >= 12, abs(delta - (shift ?? delta)) <= 2,
                    ScreenRect(before.rect.offsetBy(dx: 0, dy: -delta)).matches(ScreenRect(row.rect))
                else { throw stop("The visible rows changed or did not scroll together") }
                shift = delta
                shared.append(row)
            }
            let oldLabels = Set(old.anchors.map(\.label))
            guard let first = shared.first, let last = shared.last, first.rect.maxY <= last.rect.minY,
                anchors.contains(where: { $0.rect.minY >= last.rect.maxY && !oldLabels.contains($0.label) })
            else { throw stop("Cannot prove scrolling progress from overlapping rows and newly visible content") }
        }
    }

    struct Anchor {
        let identity: String
        let label: String
        let value: String?
        let rect: CGRect

        static func unique(in contents: [BatchElement], bounds: CGRect, obstacles: [CGRect]) -> [Anchor] {
            let labels = Dictionary(grouping: contents, by: \.label)
            return contents.compactMap { item -> Anchor? in
                guard Viewport.rows.contains(item.role), let identity = item.identity, !identity.isEmpty,
                    !item.label.isEmpty, labels[item.label]?.count == 1, let rect = item.rect, rect.valid,
                    bounds.contains(rect.cgRect), !obstacles.contains(where: { $0.intersects(rect.cgRect) })
                else { return nil }
                return Anchor(identity: identity, label: item.label, value: item.value, rect: rect.cgRect)
            }.sorted { $0.rect.minY < $1.rect.minY }
        }
    }
}

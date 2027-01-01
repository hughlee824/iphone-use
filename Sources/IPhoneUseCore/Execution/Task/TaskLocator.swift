import Foundation

/// An explicit point addresses the display. The caption describes it to
/// the planner and must never move it to a different result or edit field.
struct TaskLocator {
    let point: CGPoint
    let caption: String

    init(_ fields: TaskReply, caption: String) throws {
        guard let horizontal = fields["x"] as? NSNumber, let vertical = fields["y"] as? NSNumber,
              !isJSONBool(horizontal), !isJSONBool(vertical),
              horizontal.doubleValue.isFinite, vertical.doubleValue.isFinite else { throw TaskPlan.invalid }
        point = CGPoint(x: horizontal.doubleValue, y: vertical.doubleValue)
        self.caption = caption
    }

    func locate(on page: TaskPage, decision: TaskPage) throws -> TaskTarget {
        let live = page.frame
        guard live.display == decision.frame.display, live.screen.matches(decision.frame.screen) else {
            throw TaskTarget.missing
        }
        let pane = live.galleryPane?.cgRect.contains(point) == true
        return TaskTarget(point: point, source: pane ? "media_pane" : "caption", label: caption)
    }
}

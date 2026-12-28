import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskChoiceTests: XCTestCase {
    private func choice() throws -> TaskStep {
        try TaskStep(["op": "choose", "text": "The long road", "terms": ["Dana Lee"]])
    }

    private func title(_ ref: String, _ left: CGFloat, _ top: CGFloat, _ value: String) -> TaskElement {
        TaskElement(ref: ref, role: "text", label: value,
                    rect: ScreenRect(CGRect(x: left, y: top, width: 148, height: 30)))
    }

    func testExtraDescriptionNeverVetoesTheOnlyDelegatedTitle() throws {
        let host = try TaskHarness()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read a result"])
        let name = title("e1", 20, 300, "The long road home")
        let byline = title("e2", 20, 339, "Dana Lee")
        for elements in [[name], [name, byline]] {
            let frame = host.frame(1, elements)
            let current = TaskPage(frame, result: [:], controller: controller)
            XCTAssertEqual(try current.target(choice())?.point, name.center)
            XCTAssertNil(try TaskPage(frame, result: [:]).target(choice(), allowVision: false))
        }
    }

    func testSeparateBylineDisambiguatesColumnsOrRowsButNeverBecomesTheTapTarget() throws {
        let host = try TaskHarness()
        let controller = try TaskController(entry: .delegated, fields: ["goal": "Read a result"])
        let other = title("e1", 20, 300, "The long road")
        let positions = [CGPoint(x: 215, y: 310), CGPoint(x: 20, y: 480)]
        for (index, box) in positions.enumerated() {
            let name = title("e2", box.x, box.y, "The long road")
            let author = title("e3", box.x, box.y + 36, "Dana Lee")
            let rows = [other, name, author]
            var current = host.frame(1, rows)
            current.partial = true
            let page = TaskPage(current, result: [:], controller: controller)
            XCTAssertEqual(try page.target(choice())?.point, name.center)
            let image = host.frame(2 + index, lines: rows.map { TaskLine(text: $0.label, box: $0.box) })
            let result = try XCTUnwrap(host.reply(image)["result"] as? TaskReply)
            let visual = TaskPage(image, result: result, controller: controller) { bytes, _ in
                host.reads += 1
                return try XCTUnwrap(host.images[bytes])
            }
            XCTAssertEqual(try visual.target(choice())?.point, name.center)
        }
        XCTAssertEqual(host.reads, positions.count)
    }
}

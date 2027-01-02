import CryptoKit
import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

/// Synthetic host. It can return deliberately conflicting input and frame
/// identities, but never launches a device process or an external planner.
final class TaskHarness {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let screen = ScreenRect(CGRect(x: 0, y: 0, width: 390, height: 844))
    var images: [Data: TaskVision] = [:]
    var reads = 0
    var fields: [TaskReply] = []
    var calls: [String] = []
    var onRequest: ((String, TaskReply) -> Void)?
    var replies: [TaskReply] = []

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    static func row(_ label: String, _ top: CGFloat, role: String = "cell",
                    ref: String = "e1", value: String? = nil, focused: Bool = false) -> TaskElement {
        let box = CGRect(x: 20, y: top, width: 340, height: 44)
        var node = TaskElement(ref: ref, role: role, label: label, rect: ScreenRect(box),
                               value: value, focused: focused)
        if node.isEditor { node.state = value.map { $0.isEmpty ? "empty" : "nonempty" } ?? "unknown" }
        return node
    }

    /// Exercise the real AX projection before putting the editor in a scripted observation.
    func projectedEditor(_ value: String, label: String = "Search") throws -> TaskElement {
        let context = ScreenContext(screen: screen, scope: screen, orientation: 1, keyboardCount: 0)
        let metadata: TaskReply = [
            "backend": "apple-native", "displayID": UInt64(1), "displayRotation": "rot0",
            "sessionGeneration": "one", "screenContext": try jsonObject(JSONEncoder().encode(context)),
            "axScope": "application", "axApplicationBundleId": "test.reader", "axStatus": "available",
            "sourceTruncated": false
        ]
        let field: TaskReply = [
            "frame": ["x": 20, "y": 80, "width": 210, "height": 44], "visible": true,
            "keyboardFocus": true, "textState": "nonempty", "label": label, "value": value
        ]
        let nodes = [AXNode(index: 0, parent: nil, role: "application", attributes: [:]),
                     AXNode(index: 1, parent: 0, role: "search_field", attributes: field)]
        let capture = CapturedObservation(nodes: nodes, metadata: metadata, screenshot: Data([1]))
        return try XCTUnwrap(TaskFrame.project(capture, id: "o1").elements.first)
    }

    func frame(_ index: Int, _ nodes: [TaskElement] = [], body: UInt8? = nil, lines: [TaskLine] = []) -> TaskFrame {
        let bytes = Data([UInt8(index)])
        let id = "o\(index)"
        let file = folder.appendingPathComponent(id)
        do { try bytes.write(to: file) } catch { XCTFail(String(describing: error)) }
        images[bytes] = TaskVision(lines: lines, body: Data(repeating: body ?? UInt8(index * 32), count: 100),
                                   header: Data([0, 100]), height: screen.height)
        return TaskFrame(observation: id, screen: screen, display: "one", bundle: "test.reader",
                         digest: Data(SHA256.hash(data: bytes)), elements: nodes)
    }

    func reply(_ frame: TaskFrame, source: String? = nil, facts: TaskReply = [:]) throws -> TaskReply {
        let id = frame.observation
        let result: TaskReply = ["observation": id, "text": "obs=\(id) test",
                                 "screenshot": folder.appendingPathComponent(id).path]
        var reply: TaskReply = ["ok": true, "result": result, "taskFrame": try jsonObject(JSONEncoder().encode(frame))]
        if let source {
            var body: TaskReply = ["sourceObservationID": source, "afterObservationID": id, "transportStatus": "sent"]
            body.merge(facts) { _, new in new }
            reply["ok"] = false
            reply["outcome"] = "unknown"
            reply["error"] = ["code": "native_input_unacknowledged"]
            reply["observation"] = ["ok": true, "result": result]
            reply["result"] = body
        }
        return reply
    }

    func run(_ steps: [TaskReply], options: TaskReply = [:], planner: TaskPlanner? = nil,
             evidence: URL? = nil, cancelled: @escaping () -> Bool = { false }) throws -> TaskReply {
        var raw: TaskReply = ["goal": "Read the catalog", "steps": steps]
        raw.merge(options) { _, new in new }
        let plan = try TaskPlan(jsonData(raw))
        return try execution(plan, planner: planner, evidence: evidence, cancelled: cancelled).run(reference: "o1")
    }

    func continuous(_ controller: TaskController, planner: TaskPlanner? = nil,
                    start: String? = "o1") throws -> TaskReply {
        let run = try execution(controller.plan, planner: planner, evidence: nil, cancelled: { false })
        run.controller = controller
        return run.run(reference: start)
    }

    func execution(_ plan: TaskPlan, planner: TaskPlanner?, evidence: URL?,
                   cancelled: @escaping () -> Bool) throws -> TaskExecution {
        let run = TaskExecution(session: "example", plan: plan, evidence: evidence,
                                planner: planner, cancelled: cancelled) {
            self.calls.append($0)
            self.fields.append($1)
            self.onRequest?($0, $1)
            guard !self.replies.isEmpty else { throw TaskExecution.noFrame }
            var result = self.replies.removeFirst()
            if let lease = $1["readingLease"] as? String, $1["visualReceipt"] as? Bool == true,
               var projection = result["taskFrame"] as? TaskReply {
                projection["bundle"] = nil
                projection["visualLease"] = lease
                projection["preview"] = "current"
                result["taskFrame"] = projection
            }
            return result
        }
        run.reader = { [self] bytes, _ in
            reads += 1
            return try XCTUnwrap(images[bytes])
        }
        return run
    }
}

final class TaskPlannerStub: TaskPlanner {
    var contexts: [TaskReply] = []
    var images: [Data] = []
    var decisions: [TaskDecision] = []
    var closed = false
    var onDecision: (() -> Void)?

    func decide(_ context: TaskReply, png: Data) throws -> TaskDecision {
        onDecision?()
        contexts.append(context)
        images.append(png)
        return try XCTUnwrap(decisions.isEmpty ? nil : decisions.removeFirst())
    }

    func close() { closed = true }
}

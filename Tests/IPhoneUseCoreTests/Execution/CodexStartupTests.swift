import XCTest
@testable import IPhoneUseCore

final class CodexStartupTests: XCTestCase {
    private var thread: TaskReply {
        ["id": 1, "result": ["thread": ["id": "isolated", "ephemeral": true] as TaskReply,
                              "sandbox": ["type": "readOnly"], "modelProvider": "openai"] as TaskReply]
    }

    private func status(_ id: Int, cursor: String? = nil, tools: TaskReply = [:]) -> TaskReply {
        var body: TaskReply = ["data": [["tools": tools]]]
        body["nextCursor"] = cursor
        return ["id": id, "result": body]
    }

    private func start(_ replies: [TaskReply]) throws -> CodexStartup {
        var requests = [String]()
        var events = replies.makeIterator()
        let started = try CodexStartup(parameters: [:], send: { method, params in
            requests.append(method)
            XCTAssertEqual(method, requests.count == 1 ? "thread/start" : "mcpServerStatus/list")
            if requests.count > 2 { XCTAssertEqual(params["cursor"] as? String, "more") }
            return requests.count
        }, receive: {
            XCTAssertGreaterThanOrEqual(requests.count, 2)
            guard let event = events.next() else { throw CodexPipe.unavailable }
            return event
        })
        XCTAssertNil(events.next())
        return started
    }

    func testJoinsBothStartupRequestsInEitherOrderIncludingPagination() throws {
        let note: TaskReply = ["method": "thread/started"]
        let next = status(2, cursor: "more")
        for replies in [[thread, status(2)], [status(2), thread], [note, next, thread, status(3)],
                        [thread, next, status(3)], [next, status(3), note, thread]] {
            XCTAssertEqual(try start(replies).id, "isolated")
        }
    }

    func testUnrelatedRepliesAndLateToolsNeverReleaseAnEmptyThreadToThePlanner() {
        let next = status(2, cursor: "more")
        let rpc: TaskReply = ["id": 2, "method": "something/requestApproval", "result": [:] as TaskReply]
        let enabled: TaskReply = ["enabled": true]
        let invalid: [[TaskReply]] = [
            [thread], [status(2)], [thread, thread, status(2)], [thread, rpc], [status(1), status(2)],
            [status(2), status(2), thread], [thread, status(4)], [thread, status(2, tools: enabled)],
            [next, thread, status(3, tools: enabled)], [next, status(2), thread], [next, thread],
            [thread, ["id": 2, "error": "timeout"]]
        ]
        for replies in invalid { XCTAssertThrowsError(try start(replies)) }
    }
}

import XCTest
@testable import IPhoneUseCore

extension BatchExecutionTests {
    func testObservationAndGesturesUseOnlyCurrentFramesWithNoAXControls() throws {
        let input = """
        [{"op":"tap","x":87,"y":67},{"op":"type","text":"tree"},{"op":"press","key":"return"},
         {"op":"observe"},{"op":"swipe","fromX":42,"fromY":515,"toX":42,"toY":201},
         {"op":"long-press","x":90,"y":88},{"op":"double-tap","x":90,"y":88},
         {"op":"pinch","x":170,"y":305,"fromDistance":70,"toDistance":145}]
        """
        var index = 1
        let handler = BatchExecution(session: "test") { operation, fields in
            let current = "o\(index)"
            if operation == "batch-inspect" { return try self.inspect(current, []) }
            index += 1
            let after = "o\(index)"
            let frame = try self.inspect(after, [])
            if operation == "observe" {
                var response: Reply = ["ok": true]
                response["result"] = frame["result"]
                response["batchFrame"] = frame["frame"]
                return response
            }
            let action = try DeviceAction(operation: operation, request: fields, allowScreenText: true)
            XCTAssertEqual(action.reference.observation, current)
            var reply = self.sent(after)
            reply["result"] = ["transportStatus": "sent", "sourceObservationID": current, "afterObservationID": after]
            reply["batchFrame"] = frame["frame"]
            return reply
        }
        let result = handler.run(try BatchPlan(Data(input.utf8)), reference: "o1")
        XCTAssertEqual(result["ok"] as? Bool, true)
        XCTAssertEqual(result["completed"] as? Int, 8)
        XCTAssertEqual(handler.steps.compactMap { $0["op"] as? String },
                       ["tap", "type", "press", "observe", "swipe", "long-press", "double-tap", "pinch"])
    }
}

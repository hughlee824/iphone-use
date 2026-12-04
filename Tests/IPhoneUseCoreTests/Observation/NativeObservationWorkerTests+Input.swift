import Foundation
import XCTest
@testable import IPhoneUseCore

extension NativeObservationWorkerTests {
    func testOnlyAdvertisedScreenshotWorkerCanReadInputState() throws {
        let axWorker = try worker()
        try axWorker.prewarm()
        XCTAssertNil(axWorker.inputStateGeneration)
        let screen = try worker(kind: "screenshot", behavior: "assert command['op'] == 'inputState'")
        XCTAssertNil(screen.inputStateGeneration)
        try screen.prewarm()
        let generation = try XCTUnwrap(screen.inputStateGeneration)
        XCTAssertThrowsError(try screen.readInputState(generation: "wrong", cancelled: { false }))
        XCTAssertThrowsError(try screen.readInputState(generation: generation, cancelled: { true }))
        let first = try screen.readInputState(generation: generation, cancelled: { false })
        let second = try screen.readInputState(generation: generation, cancelled: { false })
        XCTAssertEqual(first["pid"] as? Int, second["pid"] as? Int)
        XCTAssertEqual(second["count"] as? Int, 2)
        let lhs = try XCTUnwrap(first["connectionLease"] as? [String: String])
        let rhs = try XCTUnwrap(second["connectionLease"] as? [String: String])
        XCTAssertNotEqual(lhs["requestID"], rhs["requestID"])
        _ = screen.close()
        XCTAssertThrowsError(try screen.readInputState(generation: generation, cancelled: { false }))
    }

    func testStaleInputReplyCannotBeRetriedOrReboundToReplacement() throws {
        let screen = try worker(kind: "screenshot", behavior: "if first: command['id'] = 'old-request'")
        try screen.prewarm()
        let generation = try XCTUnwrap(screen.inputStateGeneration)
        XCTAssertThrowsError(try screen.readInputState(generation: generation, cancelled: { false }))
        XCTAssertNil(screen.inputStateGeneration)
        try screen.prewarm()
        XCTAssertNotEqual(screen.inputStateGeneration, generation)
        XCTAssertThrowsError(try screen.readInputState(generation: generation, cancelled: { false }))
    }
}

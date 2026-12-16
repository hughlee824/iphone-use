import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class NativeTapEdgeTests: XCTestCase {
    private let point = CGPoint(x: 24, y: 24)
    private let rect = ScreenRect(CGRect(x: 0, y: 0, width: 48, height: 48))
    private var context: ScreenContext {
        ScreenContext(screen: rect, scope: rect, orientation: 1, keyboardCount: 0)
    }

    private func frame(_ changes: [(Int, Int)] = []) throws -> CapturedObservation {
        var patches: [(CGRect, [UInt8])] = [(CGRect(x: 12, y: 0, width: 24, height: 48), [0, 0, 0])]
        for (column, level) in changes {
            patches.append((CGRect(x: column, y: 18, width: 1, height: 12),
                            [UInt8](repeating: UInt8(level), count: 3)))
        }
        return CapturedObservation(nodes: [], metadata: [
            "backend": "apple-native", "displayID": UInt64(1), "captureSource": "coredevice_screenshot",
            "screenContext": try jsonObject(JSONEncoder().encode(context))
        ], screenshot: try screenPNG(width: 48, height: 48, patches: patches))
    }

    private func check(_ changes: [(Int, Int)], kind: String = "tap",
                       options: [String: Any] = [:], now: @escaping () -> Double = { 0 },
                       confirm: @escaping (CGPoint) -> Bool) throws -> ScreenGuard.Check {
        let request = options.merging(["reference": "o1", "x": 24, "y": 24]) { value, _ in value }
        let action = try DeviceAction(operation: kind, request: request, allowScreenText: true)
        let baseline = try ScreenGuard(png: frame().screenshot, context: context, rects: [rect], policy: .init())
        let gesture = CoordinateGesture(start: point, end: nil, screenGuard: baseline)
        let validation = try NativeGestureValidation(action: action, gesture: gesture, confirmButton: confirm)
        return try NativeInputPreflight.check(
            guard: baseline, displayID: 1, captureSource: "coredevice_screenshot", deadline: 1, maximumCaptures: 1,
            gestureValidation: validation, now: now, capture: { try self.frame(changes) }).0
    }

    func testEdgeNeedsOnePositivePointReadAndRetainsPixelEvidence() throws {
        var calls = 0
        let edge = [(12, 20), (36, 235)]
        let result = try check(edge) { point in
            calls += 1
            XCTAssertEqual(point, self.point)
            return true
        }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(result.diagnosticOnlyRegions, [0])
        XCTAssertEqual(result.regionChanges, [24.0 / 2304])
        XCTAssertThrowsError(try check(edge) { _ in false }) {
            XCTAssertEqual(($0 as? ActionFailure)?.code, "target_region_changed")
            XCTAssertEqual(($0 as? ActionFailure)?.possiblyExecuted, false)
        }
        var now = 0.0
        XCTAssertThrowsError(try check(edge, now: { now }, confirm: { _ in now = 2; return true })) {
            XCTAssertEqual(($0 as? ActionFailure)?.code, "input_preflight_timeout")
        }
    }

    func testNoPointReadOnPassExplicitGuardsOtherActionsOrVisibleChanges() throws {
        let unexpected: (CGPoint) -> Bool = { _ in XCTFail("Unexpected AX read"); return true }
        let edge = [(12, 20), (36, 235)]
        XCTAssertTrue(try check([], confirm: unexpected).accepted)
        XCTAssertThrowsError(try check(edge, kind: "double-tap", confirm: unexpected))
        XCTAssertThrowsError(try check(edge, options: ["maxRegionChange": 0], confirm: unexpected))
        XCTAssertThrowsError(try check(edge, options: ["maxScreenChange": 1], confirm: unexpected))
        for change in [[(12, 20)], [(13, 20), (38, 235)], [(12, 90), (36, 165)], edge + [(24, 20)]] {
            XCTAssertThrowsError(try check(change, confirm: unexpected))
        }
    }

    func testChangingHueAtOneEdgeDoesNotLookLikeDisplacement() {
        var before = Data(repeating: 0, count: 48 * 48 * 3)
        let index = (24 * 48 + 12) * 3
        before[index] = 128; before[index + 1] = 128
        before[index + 3] = 255; before[index + 4] = 255
        var after = before
        after[index] = 152; after[index + 1] = 104
        XCTAssertFalse(NativeTapEdge.matches(before, after, rect: rect, point: point))
    }

    func testBalancedDisplacementInOnlyOneChannelStillQualifies() {
        var before = Data(repeating: 0, count: 48 * 48 * 3)
        let index = (24 * 48 + 12) * 3
        before[index] = 128
        before[index + 3] = 255
        before[index + 6] = 255
        var after = before
        after[index] += 20
        after[index + 3] -= 20
        XCTAssertTrue(NativeTapEdge.matches(before, after, rect: rect, point: point))
    }

    func testGridUsesActualPixelCropForFractionalPoints() throws {
        let image = try ScreenImage(png: screenPNG(width: 96, height: 96))
        let crop = ScreenRect(CGRect(x: 0, y: 1.375, width: 44.125, height: 44))
        XCTAssertEqual(image.sampledRect(crop, screen: rect).cgRect,
                       CGRect(x: 0, y: 1, width: 44.5, height: 44.5))
    }

    func testClippedCellOverlappingProtectedSquareCannotTriggerPointRead() throws {
        // The cell center is 4.04 pt right of the tap, but its left edge is only 3.58 pt away.
        try assertRejected(point: CGPoint(x: 12, y: 100), column: 47, length: 3,
                           colors: ([173, 173, 173], [83, 83, 83]), changedCells: 2)
    }

    func testBalancedGreenAndBlueCannotMaskOneWayRedChange() throws {
        try assertRejected(point: CGPoint(x: 100, y: 100), column: 254, length: 12,
                           colors: ([200, 200, 200], [128, 56, 56]), changedCells: 6)
    }

    private func assertRejected(point: CGPoint, column: Int, length: Int, colors: (upper: [UInt8], lower: [UInt8]),
                                changedCells: Int) throws {
        let context = screenTestContext()
        let edge: [(CGRect, [UInt8])] = [
            (CGRect(x: column - 48, y: 252, width: 48, height: 96), [0, 0, 0]),
            (CGRect(x: column, y: 252, width: 1, height: 96), [128, 128, 128])
        ]
        let changes = [(CGRect(x: column, y: 300 - length, width: 1, height: length), colors.upper),
                       (CGRect(x: column, y: 300, width: 1, height: length), colors.lower)]
        let regions = CoordinateGesture.actionRegions(start: point, end: nil, screen: context.screen.cgRect)
        let baseline = try ScreenGuard(png: screenPNG(width: 1170, height: 2532, patches: edge),
                                       context: context, rects: regions, policy: .init())
        let image = try ScreenImage(png: screenPNG(width: 1170, height: 2532, patches: edge + changes))
        var result = try baseline.check(image: image, context: context)
        XCTAssertEqual(result.regionChanges, [Double(changedCells) / 2304])
        let request: [String: Any] = ["reference": "o1", "x": Double(point.x), "y": Double(point.y)]
        let action = try DeviceAction(operation: "tap", request: request, allowScreenText: true)
        let gesture = CoordinateGesture(start: point, end: nil, screenGuard: baseline)
        let validation = try NativeGestureValidation(action: action, gesture: gesture) { _ in
            XCTFail("Unexpected AX read")
            return true
        }
        validation.apply(to: &result, baseline: baseline, image: image)
        XCTAssertFalse(result.accepted)
    }
}

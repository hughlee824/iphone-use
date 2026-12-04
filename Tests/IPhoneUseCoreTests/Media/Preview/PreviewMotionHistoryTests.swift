import CoreVideo
import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class PreviewMotionHistoryTests: XCTestCase {
    func display(_ rotation: String = "rot0") throws -> NativeDisplay {
        try NativeDisplay(["displays": [["primary": true, "displayId": 1, "bounds": [[0, 0], [240, 360]],
                                       "pointScale": 1, "nativeOrientation": "rot0", "currentOrientation": rotation]]])
    }

    func buffer(value: UInt8, buttonChanged: Bool = false) throws -> NativeDecodedVideoFrame {
        var output: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 240, 360, kCVPixelFormatType_32BGRA, nil, &output), kCVReturnSuccess)
        let buffer = try XCTUnwrap(output)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)), stride = CVPixelBufferGetBytesPerRow(buffer)
        memset(bytes, 0, stride * 360)
        for row in 72..<120 { memset(bytes + row * stride + 48 * 4, Int32(value), 48 * 4) }
        if buttonChanged {
            for row in 180..<196 { memset(bytes + row * stride + 100 * 4, 201, 60 * 4) }
        }
        let rgba = bytes.assumingMemoryBound(to: UInt8.self)
        for row in 0..<360 {
            for column in 0..<240 { rgba[row * stride + column * 4 + 3] = 255 }
        }
        return NativeDecodedVideoFrame(pixels: buffer, nativeWidth: 240, nativeHeight: 360)
    }

    func testLearnFromDecodedBuffersBeforeInputOnlyAndDropHistoryOnGap() throws {
        let queue = DispatchQueue(label: "test.motion"), display = try display()
        let history = try XCTUnwrap(PreviewMotionHistory(display: display, queue: queue))
        let buffers = try [buffer(value: 0), buffer(value: 128)]
        func feed(_ index: Int, sequence: Int) {
            let time = 1 + Double(index) * 0.055
            history.receive(.init(image: buffers[index % 2], firstPacketAt: time - 0.005, completedAt: time,
                                  timestamp: UInt32(sequence), displayRotation: "rot0", sequence: sequence), now: time)
            queue.sync {}
        }
        for index in 0..<12 { feed(index, sequence: index + 1) }
        let query: (Double, Double) -> ScreenRect? = {
            history.region(before: $0, rotation: "rot0", context: display.context, now: $1)
        }
        XCTAssertNil(query(1.601, 1.61), "Do not use the twelfth sample from after dispatch")
        let expected = ScreenRect(CGRect(x: 36, y: 60, width: 72, height: 72))
        XCTAssertEqual(query(1.61, 1.61), expected)
        XCTAssertNil(query(1.61, 1.75), "A stalled producer cannot maintain valid history")
        XCTAssertNil(history.region(before: 1.61, rotation: "rot90", context: display.context, now: 1.61))
        feed(12, sequence: 14)
        XCTAssertNil(query(1.61, 1.67), "A decoder gap invalidates even an earlier lookup")
    }

    func testTransientAndWholeScreenMotionDoNotLearnAnExclusion() throws {
        let grid = try XCTUnwrap(PreviewMotionGrid(display: display()))
        var learner = PreviewMotionLearner(grid: grid)
        let dark = Array(repeating: UInt8(0), count: grid.rows * grid.columns * 9)
        let light = Array(repeating: UInt8(200), count: dark.count)
        for index in 0..<15 {
            XCTAssertNil(learner.record(index % 2 == 0 ? dark : light))
        }
        learner = PreviewMotionLearner(grid: grid)
        var local = dark
        local.replaceSubrange(0..<(9 * 4), with: light.prefix(9 * 4))
        for index in 0..<12 {
            XCTAssertNil(learner.record(index < 5 && index % 2 == 0 ? local : dark))
        }
    }

    func testSampleNV12LumaFromNativeCropWithoutReadingPaddingOrChroma() throws {
        let display = try display()
        let grid = try XCTUnwrap(PreviewMotionGrid(display: display))
        var output: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 256, 368, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                           nil, &output), kCVReturnSuccess)
        let buffer = try XCTUnwrap(output)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        memset(base, 195, stride * CVPixelBufferGetHeightOfPlane(buffer, 0))
        for row in 0..<360 { memset(base + row * stride, 42, 240) }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let frame = NativeVideoSnapshot.Frame(image: .init(pixels: buffer, nativeWidth: 240, nativeHeight: 360),
                                              firstPacketAt: 1, completedAt: 1.01, timestamp: 1)
        let luma = try XCTUnwrap(grid.luminance(frame, display: display))
        XCTAssertEqual(luma.count, grid.rows * grid.columns * 9)
        XCTAssertEqual(Set(luma), [42])
    }

    func testRotationAndNativeTopLeftCropInScreenPoints() throws {
        let bounds = CGRect(x: 12, y: 72, width: 48, height: 24)
        for (rotation, expected) in [
            ("rot0", bounds), ("rot90", CGRect(x: 264, y: 12, width: 24, height: 48)),
            ("rot180", CGRect(x: 180, y: 264, width: 48, height: 24)),
            ("rot270", CGRect(x: 72, y: 180, width: 24, height: 48))
        ] {
            let display = try display(rotation)
            let grid = try XCTUnwrap(PreviewMotionGrid(display: display))
            XCTAssertEqual(grid.screenRect(native: bounds, display: display)?.cgRect, expected)
        }
    }
}

import XCTest
import ImageIO
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

extension NativeCaptureTests {
    func testSharedPixelsAcceptBlackAndPreserveOriginalPNGAndFrameHash() throws {
        for level: UInt8 in [0, 8, 9, 255] {
            let png = try screenPNG(
                width: 12, height: 18,
                patches: [(CGRect(x: 0, y: 0, width: 12, height: 18), [level, level, level])])
            let cli = AppleDeviceCLI(
                device: "fixture", cancellation: NativeCancellation(), reader: { _ in
                    XCTFail("Pixel validation must not query the device"); return [:]
                })
            let attempt = AppleCaptureAttempt(cli: cli, generation: "fixture", budget: nil)
            let display = try NativeDisplay(display())
            let image = try attempt.validate(png, display: display)
            let capture = try attempt.captured(image, display: display, geometry: [:])
            XCTAssertEqual(capture.screenshot, png)
            XCTAssertEqual(image.fingerprint.hash, try FrameFingerprint(png: png).hash)
            XCTAssertNil(capture.decodedInputImage)
        }
    }

    func testInputReusesTheSameWideGamutSamplesAsTheOriginalGuard() throws {
        let png = try stripedDisplayP3PNG()
        let expected = try ScreenImage(png: png)
        let cli = AppleDeviceCLI(device: "fixture", cancellation: NativeCancellation(), reader: { _ in
            XCTFail("Validation cannot query a device")
            return [:]
        })
        let attempt = AppleCaptureAttempt(cli: cli, generation: "test", budget: NativeCaptureBudget(requestDeadline: 9))
        let display = try NativeDisplay(display())
        let image = try attempt.validate(png, display: display)
        let frame = try attempt.captured(image, display: display, geometry: [:])
        let current = try XCTUnwrap(frame.decodedInputImage)
        XCTAssertEqual(current.image.colorSpace?.name, CGColorSpace.displayP3)
        XCTAssertEqual(frame.validatedPixels?.hash, try FrameFingerprint(png: png).hash)
        let screen = ScreenRect(CGRect(x: 0, y: 0, width: 12, height: 18))
        let region = ScreenRect(CGRect(x: 0.5, y: 2.5, width: 10, height: 12))
        for rect in [screen, region] {
            XCTAssertEqual(try current.rgb(rect: rect, screen: screen, columns: 4, rows: 6),
                           try expected.rgb(rect: rect, screen: screen, columns: 4, rows: 6))
        }
    }

    private func stripedDisplayP3PNG() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 12, height: 18, bitsPerComponent: 8, bytesPerRow: 48,
            space: XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for column in 0..<12 {
            let red: CGFloat = column.isMultiple(of: 2) ? 1 : 0
            context.setFillColor([red, 1 - red, 0, 1])
            context.fill(CGRect(x: column, y: 0, width: 1, height: 18))
        }
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

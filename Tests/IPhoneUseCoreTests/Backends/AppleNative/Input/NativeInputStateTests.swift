import Foundation
import XCTest
@testable import IPhoneUseCore

final class NativeInputStateTests: XCTestCase {
    private let generation = UUID().uuidString
    private func result(_ sequence: Any, lock: Any = false, backlight: String = "activeOn") -> [String: Any] {
        ["passcodeRequired": lock, "lockdownGeneration": generation, "lockReadSequence": sequence,
         "display": ["backlightState": backlight, "displays": [
            ["primary": true, "displayId": 1, "uniqueId": "main", "bounds": [[0, 0], [120, 240]],
             "pointScale": 2, "nativeOrientation": "rot0", "currentOrientation": "rot0"]
         ]]]
    }

    func testTwoFreshReadsRequireSameUSBSessionAndIncreasingSequence() throws {
        var state = NativeInputState()
        XCTAssertTrue(try state.validate(result(41)).backlightOn)
        XCTAssertThrowsError(try state.validate(result(41)))
        XCTAssertThrowsError(try state.validate(result(40)))
        var replaced = result(42)
        replaced["lockdownGeneration"] = UUID().uuidString
        XCTAssertThrowsError(try state.validate(replaced))
        XCTAssertTrue(try state.validate(result(42)).backlightOn)
    }

    func testSecondCheckRejectsRelockOrDarkDisplay() throws {
        var state = NativeInputState()
        _ = try state.validate(result(1))
        for locked in [true, 0, "false", NSNull()] as [Any] {
            XCTAssertThrowsError(try state.validate(result(2, lock: locked)))
        }
        XCTAssertThrowsError(try state.validate(result(2, backlight: "off")))
    }

    func testInvalidEvidenceCannotAuthorizeTheFirstRead() throws {
        var state = NativeInputState()
        for invalid in [false, true, 1.0, 1.5, 0, -1, "1", NSNull(), UInt64.max] as [Any] {
            XCTAssertThrowsError(try state.validate(result(invalid)), "sequence \(invalid)")
        }
        for key in result(1).keys {
            var missing = result(1)
            missing[key] = nil
            XCTAssertThrowsError(try state.validate(missing))
        }
    }

    func testBothInputPathsRequireAnExplicitJSONBooleanFalse() throws {
        let display = try XCTUnwrap(result(1)["display"] as? [String: Any])
        for literal in ["false", "true", "0", "0.0", "1", "null", #""false""#, "[]", "{}"] {
            let reply = try jsonObject(Data("{\"passcodeRequired\":\(literal)}".utf8))
            var state = NativeInputState()
            let payload = result(1).merging(reply) { _, value in value }
            let persistent = try? state.validate(payload)
            let compatibility = try? NativeCaptureChecks.read {
                $0.last == "lockState" ? reply : display
            }
            XCTAssertEqual(persistent != nil, literal == "false", literal)
            XCTAssertEqual(compatibility != nil, literal == "false", literal)
        }
    }
}

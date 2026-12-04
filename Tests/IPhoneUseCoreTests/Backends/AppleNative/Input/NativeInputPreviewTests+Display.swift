import Foundation
import XCTest
@testable import IPhoneUseCore

extension NativeInputPreviewTests {
    func testIndependentDeviceDisplayMustStillMatchThePreviewReference() throws {
        func display(_ id: Int, unique: String = "main", rotation: String = "rot0") throws -> NativeDisplay {
            try NativeDisplay(["backlightState": "activeOn", "displays": [
                ["primary": true, "displayId": id, "uniqueId": unique, "bounds": [[0, 0], [120, 240]],
                 "pointScale": 2, "nativeOrientation": "rot0", "currentOrientation": rotation]
            ]])
        }
        let live = try display(1)
        var source: [String: Any] = ["displayID": UInt64(1), "displayUniqueID": "main",
            "displayRotation": "rot0", "nativeRotation": "rot0", "pointScale": 2.0,
            "screenshotWidth": 120, "screenshotHeight": 240]
        func matches(_ current: NativeDisplay) -> Bool {
            NativeInputFrames.displayMatches(current, context: live.context, source: source)
        }
        XCTAssertTrue(matches(live))
        XCTAssertFalse(matches(try display(2)))
        XCTAssertFalse(matches(try display(1, unique: "second")))
        XCTAssertFalse(matches(try display(1, rotation: "rot180")))
        source["pointScale"] = 3.0
        XCTAssertFalse(matches(live))
    }
}

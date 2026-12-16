import XCTest
@testable import IPhoneUse

final class GestureGuardOptionsTests: XCTestCase {
    func testExplicitZeroRemainsDistinctFromAnUnspecifiedLimit() throws {
        let ordinary = try ScreenGuardOptions.parse([])
        XCTAssertNil(ordinary.fields(coordinateTap: true)["maxRegionChange"])
        XCTAssertEqual(ordinary.fields()["maxRegionChange"] as? Double, 0)
        let strict = try ScreenGuardOptions.parse(["--max-region-change", "0"])
        XCTAssertEqual(strict.fields(coordinateTap: true)["maxRegionChange"] as? Double, 0)
    }
}

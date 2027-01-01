import XCTest
@testable import IPhoneUse

final class GestureGuardOptionsTests: XCTestCase {
    func testExplicitZeroRemainsDistinctFromAnUnspecifiedLimit() throws {
        let ordinary = try ScreenGuardOptions.parse([])
        XCTAssertNil(ordinary.fields()["maxRegionChange"])
        XCTAssertNil(ordinary.fields()["maxScreenChange"])
        let strict = try ScreenGuardOptions.parse(["--max-region-change", "0"])
        XCTAssertEqual(strict.fields()["maxRegionChange"] as? Double, 0)
    }
}

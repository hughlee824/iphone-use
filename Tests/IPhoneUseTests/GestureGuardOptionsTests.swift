import XCTest
@testable import IPhoneUse

final class GestureGuardOptionsTests: XCTestCase {
    func testExplicitZeroRemainsDistinctFromAnUnspecifiedLimit() throws {
        let ordinary = try ScreenGuardOptions.parse([])
        XCTAssertNil(ordinary.fields(preserveDefault: true)["maxRegionChange"])
        XCTAssertEqual(ordinary.fields()["maxRegionChange"] as? Double, 0)
        let strict = try ScreenGuardOptions.parse(["--max-region-change", "0"])
        XCTAssertEqual(strict.fields(preserveDefault: true)["maxRegionChange"] as? Double, 0)
    }
}

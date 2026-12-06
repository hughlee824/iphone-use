import AppKit
import XCTest
@testable import IPhoneUse

final class ViewerHealthTests: XCTestCase {
    @MainActor
    func testDeviceNameTooltipTracksStatusWithoutRawServiceError() throws {
        _ = NSApplication.shared
        let identity = ViewerIdentity(frame: NSRect(x: 0, y: 0, width: 385, height: 32))
        let name = try XCTUnwrap(identity.subviews.compactMap { $0 as? NSTextField }.first)
        let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
        let failure = ViewerHealth.resolve(["error": "internal detail", "mediaHealthy": true], displayedAge: 0)
        XCTAssertEqual(failure, .unavailable)
        for state in [failure, .switching, .live] {
            identity.update(model: "iPhone", health: state, canToggle: false, drawn: false)
            XCTAssertEqual(name.toolTip, "iPhone · " + state.label(chinese: chinese))
            XCTAssertEqual(name.stringValue, "iPhone")
        }
    }

    func testSharedWebIndicatorCases() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("scripts/tests/fixtures/preview-health.json"))
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertFalse(rows.isEmpty)
        for row in rows {
            let state = try XCTUnwrap(row["state"] as? [String: Any])
            let health = ViewerHealth.resolve(state, displayedAge: row["displayedAge"] as? Double)
            XCTAssertEqual(health.kind.rawValue, row["kind"] as? String)
            XCTAssertEqual(health.label(chinese: false), row["label"] as? String)
        }
    }

    @MainActor
    func testQuietFrameRemainsVisibleAndClearedImageCannotReportLive() throws {
        _ = NSApplication.shared
        let surface = ViewerSurface(frame: NSRect(x: 0, y: 0, width: 385, height: 740))
        let context = try XCTUnwrap(CGContext(data: nil, width: 20, height: 40, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        surface.present(try XCTUnwrap(context.makeImage()), rotation: "rot0")
        let screen = try XCTUnwrap(surface.layer?.sublayers?.first)
        surface.updateHealth(.live)
        XCTAssertEqual(surface.health, .live)
        surface.updateHealth(.waiting)
        XCTAssertNotNil(screen.contents)
        XCTAssertEqual(surface.health, .waiting)
        surface.clear(health: .unavailable)
        surface.updateHealth(.live)
        XCTAssertNil(screen.contents)
        XCTAssertEqual(surface.health, .unavailable)
    }
}

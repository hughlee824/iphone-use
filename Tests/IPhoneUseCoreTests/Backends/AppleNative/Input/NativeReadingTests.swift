import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

extension NativeGestureValidationTests {
    private func readingFrame(extra: String? = nil, unknown: Int = 0, gray: UInt8 = 255,
                              size: Int = 4) throws -> CapturedObservation {
        let roles = ["scroll_view", "text", "text"] + (extra.map { [$0] } ?? [])
        let nodes = roles.enumerated().map { index, role in
            AXNode(index: index, parent: index == 0 ? nil : 0, role: role, attributes: [
                "label": "Row \(index)", "visible": true,
                "frame": ["x": 60, "y": 100, "width": 240, "height": 650]
            ])
        }
        return CapturedObservation(nodes: nodes, metadata: [
            "backend": "apple-native", "displayID": UInt64(1), "displayUniqueID": "display",
            "displayRotation": "rot0", "nativeRotation": "rot0", "captureSource": "coredevice_screenshot",
            "screenContext": try jsonObject(JSONEncoder().encode(screenTestContext())),
            "axStatus": "available", "axScope": "application", "sourceTruncated": false,
            "axCleanup": ["connectionLease": ["generation": UUID().uuidString, "state": "current"]],
            "axCollection": ["visibilityCoverage": "semantic_candidates", "unknownVisibilityCandidateCount": unknown]
        ], screenshot: try screenPNG(patches: [(CGRect(x: 98, y: 698, width: size, height: size), [gray, gray, gray])]))
    }

    func testManualAndLeasedSwipesShareDirectDispatchAndHonorExplicitThresholds() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let cache = ObservationCache(directory: url)
        _ = try cache.store(readingFrame(unknown: 1))
        let lease = UUID().uuidString
        let request: [String: Any] = [
            "reference": "o1", "fromX": 100, "fromY": 700, "toX": 100, "toY": 230,
            "includeTaskFrame": true, "taskReadingScroll": true
        ]
        func target(_ options: [String: Any] = [:], leased: Bool = true) throws -> ObservedTarget {
            let action = try DeviceAction(operation: "swipe", request: request.merging(options) { $1 },
                                          allowScreenText: true)
            return try cache.resolveTarget(for: action, readingLease: leased ? lease : nil)
        }
        XCTAssertNotNil(try target().directGesture)
        XCTAssertNotNil(try target(["toY": 600]).directGesture)
        XCTAssertNotNil(try target(["fromX": 300, "toY": 700]).directGesture)
        XCTAssertNotNil(try target(leased: false).directGesture)
        for options: TaskReply in [["taskReadingScroll": false], ["includeTaskFrame": false], ["velocity": 500]] {
            XCTAssertNotNil(try target(options).directGesture)
        }
        for options: TaskReply in [["maxRegionChange": 0], ["maxScreenChange": 0.01]] {
            XCTAssertNotNil(try target(options).gesture)
        }
        _ = try cache.store(readingFrame(gray: 20, size: 32))
        XCTAssertThrowsError(try target()) { XCTAssertEqual(($0 as? IPhoneUseError)?.code, "stale_reference") }
    }
}

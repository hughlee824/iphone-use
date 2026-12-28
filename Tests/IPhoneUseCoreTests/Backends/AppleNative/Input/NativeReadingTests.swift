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

    func testNoiseThresholdIsPerSampledChannel() {
        let base = Data(repeating: 255, count: ScreenGuard.regionSide * ScreenGuard.regionSide * 3)
        var sample = base
        sample[0] = 243
        XCTAssertTrue(NativeScrollNoise.lowAmplitude(base, sample))
        sample[0] = 242
        XCTAssertFalse(NativeScrollNoise.lowAmplitude(base, sample))
        XCTAssertFalse(NativeScrollNoise.lowAmplitude(base, sample.dropLast()))
    }

    func testOnlyLeasedDefaultTaskSwipesUseTheDisplayDirectly() throws {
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
        XCTAssertTrue(try target().delegatedSwipe)
        XCTAssertTrue(try target(["toY": 600]).delegatedSwipe)
        XCTAssertTrue(try target(["fromX": 300, "toY": 700]).delegatedSwipe)
        XCTAssertFalse(try target(leased: false).delegatedSwipe)
        for options: [String: Any] in [["taskReadingScroll": false], ["includeTaskFrame": false],
                                      ["maxRegionChange": 0.0], ["maxScreenChange": 0.01], ["velocity": 500]] {
            XCTAssertFalse(try target(options).delegatedSwipe)
        }
        _ = try cache.store(readingFrame(gray: 20, size: 32))
        XCTAssertThrowsError(try target()) { XCTAssertEqual(($0 as? IPhoneUseError)?.code, "stale_reference") }
    }

    func testReadingSurfaceRequiresCompleteVisibilityAndNoControlsNearTouch() throws {
        let point = CGPoint(x: 100, y: 700)
        XCTAssertTrue(try NativeScrollNoise.reading(readingFrame(), at: point))
        XCTAssertFalse(try NativeScrollNoise.reading(readingFrame(), at: .zero))
        XCTAssertFalse(try NativeScrollNoise.reading(readingFrame(unknown: 1), at: point))
        for role in ["button", "switch", "search_field", "text_view", "alert", "keyboard", "link"] {
            XCTAssertFalse(try NativeScrollNoise.reading(readingFrame(extra: role), at: point), role)
        }
    }

    func testReadingSwipeCorroboratesOnlyMinorNoiseWithoutChangingTheMeasuredScore() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let cache = ObservationCache(directory: url)
        _ = try cache.store(readingFrame())
        let request = ["reference": "o1", "fromX": 100, "fromY": 700, "toX": 100, "toY": 230] as [String: Any]
        func check(_ gray: UInt8, _ options: [String: Any] = [:]) throws -> ScreenGuard.Check {
            let action = try DeviceAction(operation: "swipe", request: request.merging(options) { $1 },
                                          allowScreenText: true)
            let target = try cache.resolveTarget(for: action)
            let gesture = try XCTUnwrap(target.gesture)
            XCTAssertEqual(target.readingSurface, options.isEmpty)
            XCTAssertEqual(AXDemand.afterGesture(action, gesture: gesture, requireFull: true), .full)
            if options.isEmpty {
                XCTAssertEqual(AXDemand.afterGesture(action, gesture: gesture, requireFull: false), .reading)
            }
            let test = try NativeGestureValidation(action: action, gesture: gesture,
                                                   verifiedReading: target.readingSurface)
            let current = try readingFrame(gray: gray)
            return try NativeInputPreflight.check(
                guard: gesture.screenGuard, displayID: 1, displayRotation: "rot0", displayUniqueID: "display",
                captureSource: "coredevice_screenshot", deadline: 8, maximumCaptures: 1,
                gestureValidation: test, now: { 0 }, capture: { current }).0
        }
        let minor = try check(245)
        XCTAssertTrue(minor.accepted)
        XCTAssertGreaterThan(minor.regionChanges[0], 0)
        XCTAssertTrue(minor.diagnosticOnlyRegions.contains(0))
        XCTAssertThrowsError(try check(20))
        XCTAssertThrowsError(try check(245, ["velocity": 500]))
        XCTAssertThrowsError(try check(245, ["maxRegionChange": 0.0]))
        XCTAssertThrowsError(try check(245, ["toX": 240]))
    }
}

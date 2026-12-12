import Foundation
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

extension NativePreviewTests {
    private func homeFacts(_ id: String, release: Double = 5) -> [String: Any] {
        let check: [String: Any] = ["captureSource": "preview_decoded_frame", "captureID": id,
                                    "stage": "before_input", "screenGuard": ["accepted": true], "inTime": true]
        return ["transportStatus": "sent", "button": "home", "buttonReleaseQueued": true,
                "hostCompletedUptime": release, "preInputChecks": [check]]
    }

    func testHomeRequiresQueuedReleaseAndFinalValidatedPreviewGuard() throws {
        let id = UUID(), facts = homeFacts(id.uuidString)
        func request(_ changes: [String: Any]) -> PreviewTapRequest? {
            PreviewTapRequest(actionResult: facts.merging(changes) { _, new in new }, rotation: "rot0",
                              context: screenTestContext(), ignoring: nil, kind: .home)
        }
        XCTAssertTrue(PreviewTapRequest.homeReleased(facts))
        XCTAssertFalse(PreviewTapRequest.homeReleased(nil))
        XCTAssertNil(request(["button": "power"]))
        XCTAssertNil(request(["transportStatus": "failed"]))
        XCTAssertNil(request(["buttonReleaseQueued": false, "contactReleaseQueued": true]))
        let checks = try XCTUnwrap(facts["preInputChecks"] as? [[String: Any]])
        for bad in [["captureSource": "instruments_screenshot"], ["captureID": "bad"], ["stage": "earlier"]] {
            let last = checks[0].merging(bad) { _, new in new }
            XCTAssertNil(request(["preInputChecks": checks + [last]]))
        }
        let valid = try XCTUnwrap(request([:]))
        XCTAssertEqual(valid.homeGuardID, id)
        XCTAssertEqual(valid.earliestFirstPacket, 5.4)
        XCTAssertTrue(valid.validFloor)
        var wire = try jsonObject(JSONEncoder().encode(valid))
        wire["earliestFirstPacket"] = 5.0
        XCTAssertFalse(try JSONDecoder().decode(PreviewTapRequest.self, from: jsonData(wire)).validFloor)
        wire["earliestFirstPacket"] = 5.4
        wire.removeValue(forKey: "homeGuardID")
        XCTAssertFalse(try JSONDecoder().decode(PreviewTapRequest.self, from: jsonData(wire)).validFloor)
    }

    func testHomeWaitsForMoreThanOnePercentChangeFromGuardPixels() throws {
        let pixels = try FrameFingerprint(png: screenPNG(width: 100, height: 100))
        let sample = PreviewFrameDescriptor(firstPacket: 1, completed: 1.01, displayID: 1,
            nativeWidth: 100, nativeHeight: 100, rotation: "rot0", scale: 1, uniqueID: nil,
            nativeRotation: "rot0", pin: UUID(), sequence: 1)
        let proof = PreviewGuardProof(sample: sample, context: screenTestContext(), hash: pixels.hash)
        let baseline = PreviewHomeGuard(proof: proof, pixels: pixels)
        func image(_ width: Int) throws -> FrameFingerprint {
            let rect = CGRect(x: 0, y: 0, width: width, height: 10)
            return try FrameFingerprint(png: screenPNG(width: 100, height: 100, patches: [(rect, [0, 0, 0])]))
        }
        XCTAssertFalse(try baseline.changed(to: pixels))
        XCTAssertFalse(try baseline.changed(to: image(10)))
        XCTAssertTrue(try baseline.changed(to: image(11)))
        XCTAssertThrowsError(try baseline.changed(to: FrameFingerprint(png: screenPNG(width: 100, height: 99))))
        let facts = homeFacts(sample.pin.uuidString)
        let request = try XCTUnwrap(PreviewTapRequest(actionResult: facts, rotation: "rot0",
                                                     context: proof.context, ignoring: nil, kind: .home))
        let selected = try image(30)
        let ref = PreviewTapReference(request: request, sample: sample, pixels: selected, homeGuard: baseline)
        XCTAssertNoThrow(try ref.validateRefresh(selected))
        XCTAssertNoThrow(try ref.validateRefresh(image(20)))
        XCTAssertThrowsError(try ref.validateRefresh(image(10)))
        XCTAssertThrowsError(try ref.validateRefresh(pixels))
    }

    func testHomeGuardIsOneShotAndCannotCrossBindingOrRotation() throws {
        try withStandalonePreview { preview, prepared, receiver, send, _ in
            let identity = ("fixture", "session"), deadline = ProcessInfo.processInfo.systemUptime + 2
            let binding = try prepared.observationBinding(identity: identity, deadline: deadline)
            let observation = try standaloneRead(preview) {
                try prepared.observationFrame(binding, deadline: deadline)
            } sendNext: { _ = try self.guardTestFrame(receiver, send: send, sequence: 2) }
            XCTAssertNil(preview.queue.sync { preview.homeGuard })
            let context = try XCTUnwrap(binding.context)
            let checked = try standaloneRead(preview) {
                try prepared.guardFrame(context: context, source: observation.metadata,
                                        identity: identity, deadline: deadline, home: true)
            } sendNext: { _ = try self.guardTestFrame(receiver, send: send, sequence: 3) }
            let id = try XCTUnwrap(checked.metadata["captureID"] as? String)
            let facts = homeFacts(id, release: ProcessInfo.processInfo.systemUptime)
            let request = try XCTUnwrap(PreviewTapRequest(actionResult: facts, rotation: "rot0", context: context,
                                                          ignoring: nil, kind: .home))
            try checkHomeGuard(preview, request: request, checked: checked)
        }
    }

    func testHomeReusesIdlePixelsButNeedsItsOwnGuardCheckedBeforeRelease() throws {
        try withStandalonePreview { preview, prepared, receiver, send, _ in
            let identity = ("fixture", "session"), deadline = ProcessInfo.processInfo.systemUptime + 5
            let binding = try prepared.observationBinding(identity: identity, deadline: deadline)
            let source = try standaloneRead(preview) {
                try prepared.observationFrame(binding, deadline: deadline)
            } sendNext: { _ = try self.guardTestFrame(receiver, send: send, sequence: 2) }
            let context = try XCTUnwrap(binding.context)
            Thread.sleep(forTimeInterval: 0.55)
            report(2, to: receiver)
            let guardFrame = try prepared.guardFrame(context: context, source: source.metadata, identity: identity,
                                                       deadline: deadline, allowIdle: true, home: true)
            try prepared.verifyGuardFrame(guardFrame, deadline: deadline)
            let checked = try XCTUnwrap(guardFrame.metadata["idleTapCheckedAt"] as? Double)
            let id = try XCTUnwrap(guardFrame.metadata["captureID"] as? String)
            XCTAssertNotEqual(id, source.metadata["captureID"] as? String)
            XCTAssertEqual(guardFrame.metadata["previewFrameSequence"] as? Int,
                           source.metadata["previewFrameSequence"] as? Int)
            func request(_ release: Double) throws -> PreviewTapRequest {
                try XCTUnwrap(PreviewTapRequest(actionResult: homeFacts(id, release: release), rotation: "rot0",
                                                context: context, ignoring: nil, kind: .home))
            }
            let early = try request(checked - 0.1)
            try preview.queue.sync {
                XCTAssertThrowsError(try preview.takeHomeGuard(early, generation: preview.generation))
            }
            try checkHomeGuard(preview, request: request(ProcessInfo.processInfo.systemUptime), checked: guardFrame)
        }
    }

    private func checkHomeGuard(_ preview: NativePreview, request: PreviewTapRequest,
                                checked: CapturedObservation) throws {
        let wrong = homeFacts(UUID().uuidString, release: request.release)
        let other = try XCTUnwrap(PreviewTapRequest(actionResult: wrong, rotation: "rot0", context: request.context,
                                                   ignoring: nil, kind: .home))
        try preview.queue.sync {
            let generation = preview.generation
            XCTAssertThrowsError(try preview.takeHomeGuard(other, generation: generation))
            XCTAssertThrowsError(try preview.takeHomeGuard(request, generation: "old"))
            let consumed = try XCTUnwrap(preview.takeHomeGuard(request, generation: generation))
            XCTAssertEqual(consumed.pixels.hash, checked.validatedPixels?.hash)
            XCTAssertThrowsError(try preview.takeHomeGuard(request, generation: generation))
            preview.retainHomeGuard(consumed.proof, pixels: consumed.pixels)
            preview.bindingGeneration += 1
            XCTAssertNil(preview.homeGuard)
            preview.retainHomeGuard(consumed.proof, pixels: consumed.pixels)
            preview.display = nil
            XCTAssertNil(preview.homeGuard)
        }
    }
}

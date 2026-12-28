import Foundation
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

extension NativePreviewTests {
    private func homeFacts(_ id: String, release: Double = 5) -> [String: Any] {
        return ["transportStatus": "sent", "button": "home", "buttonReleaseQueued": true,
                "hostCompletedUptime": release, "homeBaselineID": id]
    }

    func testHomePreviewRequiresQueuedReleaseAndPinnedBaseline() throws {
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
        XCTAssertNil(request(["homeBaselineID": NSNull()]))
        XCTAssertNil(request(["homeBaselineID": "invalid"]))
        XCTAssertNil(PreviewTapRequest(actionResult: facts, rotation: "rot0", context: screenTestContext(),
                                       ignoring: nil, kind: .tap))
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
        let baseline = PreviewTransitionGuard(proof: proof, pixels: pixels)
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
        let early = PreviewTapReference(request: request, sample: sample, pixels: selected, transitionGuard: baseline)
        XCTAssertThrowsError(try early.validateRefresh(selected))
        let current = PreviewFrameDescriptor(firstPacket: 5.5, completed: 5.51, displayID: 1,
            nativeWidth: 100, nativeHeight: 100, rotation: "rot0", scale: 1, uniqueID: nil,
            nativeRotation: "rot0", pin: UUID(), sequence: 2)
        let ref = PreviewTapReference(request: request, sample: current, pixels: selected, transitionGuard: baseline)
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
            // No new video packet is sent. Only a one-shot reference ID crosses the wire.
            let id = try prepared.homeBaseline(device: identity.0, source: observation.metadata).uuidString
            XCTAssertNotEqual(id, observation.metadata["captureID"] as? String)
            let facts = homeFacts(id, release: ProcessInfo.processInfo.systemUptime)
            let request = try XCTUnwrap(PreviewTapRequest(actionResult: facts, rotation: "rot0", context: context,
                                                          ignoring: nil, kind: .home))
            try checkHomeGuard(preview, request: request, checked: observation)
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
            let id = try prepared.homeBaseline(device: identity.0, source: source.metadata).uuidString
            let proof = try XCTUnwrap(preview.queue.sync { preview.homeGuard?.proof })
            let checked = try XCTUnwrap(proof.idleCheckedAt)
            XCTAssertNotEqual(id, source.metadata["captureID"] as? String)
            XCTAssertEqual(proof.sample.sequence, source.metadata["previewFrameSequence"] as? Int)
            func request(_ release: Double) throws -> PreviewTapRequest {
                try XCTUnwrap(PreviewTapRequest(actionResult: homeFacts(id, release: release), rotation: "rot0",
                                                context: context, ignoring: nil, kind: .home))
            }
            let early = try request(checked - 0.1)
            try preview.queue.sync {
                XCTAssertThrowsError(try preview.takeHomeGuard(early, generation: preview.generation))
            }
            try checkHomeGuard(preview, request: request(ProcessInfo.processInfo.systemUptime), checked: source)
        }
    }

    func testHomeBaselineCannotMoveBetweenOwnersOrUseUnverifiedIdlePixels() throws {
        try withStandalonePreview { preview, prepared, receiver, send, replaceOwner in
            let identity = ("fixture", "session"), deadline = ProcessInfo.processInfo.systemUptime + 2
            let binding = try prepared.observationBinding(identity: identity, deadline: deadline)
            let source = try standaloneRead(preview) {
                try prepared.observationFrame(binding, deadline: deadline)
            } sendNext: { _ = try self.guardTestFrame(receiver, send: send, sequence: 2) }
            Thread.sleep(forTimeInterval: 0.55)
            XCTAssertThrowsError(try prepared.homeBaseline(device: identity.0, source: source.metadata)) {
                XCTAssertEqual(PreviewInputFailure.reason(for: $0), "idle_unverified")
            }
            XCTAssertNil(preview.queue.sync { preview.homeGuard })
            _ = try guardTestFrame(receiver, send: send, sequence: 3)
            var wrongLease = source.metadata
            wrongLease["previewGuardLease"] = "retired"
            XCTAssertThrowsError(try prepared.homeBaseline(device: identity.0, source: wrongLease)) {
                XCTAssertEqual(PreviewInputFailure.reason(for: $0), "binding_changed")
            }
            try replaceOwner()
            XCTAssertThrowsError(try prepared.homeBaseline(device: identity.0, source: source.metadata))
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

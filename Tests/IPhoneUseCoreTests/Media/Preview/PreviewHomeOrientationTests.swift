import Foundation
import IPhoneUseRunnerSupport
import XCTest
@testable import IPhoneUseCore

extension NativePreviewTests {
    func testHomeRejectsDecoderOnlyRotationBeforeOrAfterTakingGuard() throws {
        try exerciseHomeOrientation(rotated: true)
    }

    func testHomeAllowsResolutionDipWithUnchangedOrientation() throws {
        try exerciseHomeOrientation(rotated: false)
    }

    private func exerciseHomeOrientation(rotated: Bool) throws {
        let preview = try NativePreview(port: 0)
        defer { preview.close() }
        let display = try previewDisplay(backlight: "activeOn")
        let full = try decodedImage(canvas: (16, 32), native: (12, 18), active: (16, 32))
        let low = try decodedImage(canvas: (16, 32), native: (12, 18), active: (16, 16))
        let profiles: [UInt8: UInt8] = [1: 0x90, 2: rotated ? 0x93 : 0x90, 3: 0x90]
        let decode: (NativeVideoAccessUnit) -> NativeDecodedVideoFrame = {
            $0.timestamp == 2 && !rotated ? low : full
        }
        try withPreviewReceiver(profiles: profiles, decode: decode) { receiver, send in
            preview.attach(receiver, display: display)
            let generation = preview.generation
            func sample(_ sequence: UInt8) throws -> PreviewFrameDescriptor {
                let frame = try guardTestFrame(receiver, send: send, sequence: sequence)
                return try preview.queue.sync {
                    try preview.fullCandidate(frame, display: display, rotation: display.rotation,
                                              context: display.context).sample
                }
            }
            let initial = try sample(1)
            let pixels = try FrameFingerprint(png: screenPNG(width: 12, height: 18))
            let proof = PreviewGuardProof(sample: initial, context: display.context, hash: pixels.hash)
            preview.queue.sync { preview.retainHomeGuard(proof, pixels: pixels) }
            // The host never saw the intermediate display or requested the intermediate pixels.
            _ = try guardTestFrame(receiver, send: send, sequence: 2, includeReduced: true)
            let final = try sample(3)
            XCTAssertEqual(preview.generation, generation)
            XCTAssertEqual(initial.rotation, final.rotation)
            XCTAssertNotEqual(initial.observationGeometry, final.observationGeometry)
            try assertHomeOrientation(preview, proof: proof, candidate: final, rotated: rotated)
        }
    }

    private func assertHomeOrientation(_ preview: NativePreview, proof: PreviewGuardProof,
                                       candidate: PreviewFrameDescriptor, rotated: Bool) throws {
        let check: [String: Any] = ["captureSource": "preview_decoded_frame", "stage": "before_input",
            "captureID": proof.sample.pin.uuidString, "screenGuard": ["accepted": true], "inTime": true]
        let facts: [String: Any] = ["transportStatus": "sent", "button": "home", "buttonReleaseQueued": true,
            "hostCompletedUptime": proof.sample.completed, "preInputChecks": [check]]
        let request = try XCTUnwrap(PreviewTapRequest(actionResult: facts, rotation: "rot0", context: proof.context,
                                                      ignoring: nil, kind: .home))
        try preview.queue.sync {
            let original = try XCTUnwrap(preview.homeGuard)
            if rotated {
                XCTAssertThrowsError(try original.verifyOrientation(of: candidate))
                XCTAssertThrowsError(try preview.takeHomeGuard(request, generation: preview.generation))
            } else {
                XCTAssertNoThrow(try original.verifyOrientation(of: candidate))
                XCTAssertNotNil(try preview.takeHomeGuard(request, generation: preview.generation))
            }
        }
    }
}

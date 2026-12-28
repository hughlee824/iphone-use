import Foundation
import IPhoneUseRunnerSupport
import Vision

/// Workers own immutable pixels, never sessions, controls or target references.
final class TaskRecognition {
    private static let queue = DispatchQueue(label: "iphone-use.local-recognition", qos: .userInitiated)
    private static let quick = DispatchQueue(label: "iphone-use.reading-recognition", qos: .userInitiated)
    private let ready = DispatchGroup()
    private var result: Result<TaskVision, Error>?

    init(data: Data, screen: ScreenRect, quick: Bool = false, reader: @escaping TaskPage.Reader) {
        ready.enter()
        let worker = quick ? Self.quick : Self.queue
        worker.async { [self] in
            defer { ready.leave() }
            result = Result { try reader(data, screen) }
        }
    }

    func value(until deadline: DispatchTime) throws -> TaskVision {
        guard ready.wait(timeout: deadline) == .success, let result else {
            throw IPhoneUseError("task_ocr_unavailable", "Read the current screenshot or visible AX labels")
        }
        return try result.get()
    }

    static func request(quick: Bool = false) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = quick ? .fast : .accurate
        request.usesLanguageCorrection = false
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        let local = Locale.preferredLanguages.first(where: supported.contains)
        var languages = quick ? ["en-US"] : ["zh-Hans", "en-US"]
        if let local, !languages.contains(local) { languages.insert(local, at: 0) }
        request.recognitionLanguages = languages
        return request
    }

    static func prewarm() {
        queue.async {
            autoreleasepool {
                // Use a synthetic glyph pattern while the device opens the requested app.
                guard let context = CGContext(data: nil, width: 256, height: 80, bitsPerComponent: 8, bytesPerRow: 256,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return }
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: 256, height: 80))
                context.setFillColor(gray: 0, alpha: 1)
                for position in stride(from: 24, to: 230, by: 22) {
                    context.fill(CGRect(x: position, y: 26, width: 5, height: 26))
                    context.fill(CGRect(x: position, y: 48, width: 13, height: 4))
                }
                if let image = context.makeImage() {
                    try? VNImageRequestHandler(cgImage: image).perform([request()])
                }
            }
        }
    }
}

/// A delegate often gets another capture while the planner is thinking.
/// Share *recognition*, including in-flight work, never the old page. Each
/// caller has already read and authenticated its own screenshot.
final class TaskRecognitionCache {
    private struct Key: Equatable {
        let digest: Data
        let screen: ScreenRect
        let display: String
        let bundle: String?
        let owner: String?
        let generation: String?
        let lease: String?
        let geometry: String?
        let quick: Bool
    }

    private var jobs: [(Key, TaskRecognition)] = []

    func job(for frame: TaskFrame, quick: Bool, create: () -> TaskRecognition) -> TaskRecognition {
        let key = Key(digest: frame.digest, screen: frame.screen, display: frame.display, bundle: frame.bundle,
                      owner: frame.previewOwner, generation: frame.preview, lease: frame.visualLease,
                      geometry: frame.geometry, quick: quick)
        if let index = jobs.firstIndex(where: { $0.0 == key }) {
            let match = jobs.remove(at: index)
            jobs.append(match)
            return match.1
        }
        let result = create()
        if jobs.count == 6 { jobs.removeFirst() }
        jobs.append((key, result))
        return result
    }
}

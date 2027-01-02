import Foundation
import IPhoneUseRunnerSupport
import Vision

struct TaskLine {
    let text: String
    let box: CGRect
    var confidence: Float = 1

    var key: String { TaskString.key(text) }
}

enum TaskString {
    static func key(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: .controlCharacters).joined()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func contains(_ text: String, _ term: String) -> Bool {
        let needle = key(term)
        return !needle.isEmpty && key(text).contains(needle)
    }

    static func latin(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter(CharacterSet.letters.contains)
        return !letters.isEmpty && letters.allSatisfy { $0.value <= 0x024F }
    }
}

struct TaskVision {
    let lines: [TaskLine]
    // Low-confidence captions can suggest where to pause or request AX.
    // Keep them out of tap targets, reported text and value matching.
    var headingHints: [TaskLine] = []
    let body: Data
    let header: Data
    let height: CGFloat
    var edges: [UInt64] = []
    var scrollIndicator: TaskScrollIndicator?
    var textAvailable = true
    var fastReading = false

    /// Reuse the RGB samples already collected for reading. A populated
    /// heading over a solid background often precedes the document body.
    /// This is a hint for a single read, never a requirement for scrolling.
    var headerWithoutBody: Bool { Self.headerWithoutBody(in: body) }

    static func headerWithoutBody(in body: Data) -> Bool {
        guard body.count >= 12, body.count.isMultiple(of: 6) else { return false }
        return unpaintedResult(in: body) && !sparse(body.prefix(body.count / 2))
    }

    /// A spinner can animate on an otherwise blank result. Treat isolated
    /// dots as a hint to replace one image, never as an answer or failure.
    static func unpaintedResult(in body: Data) -> Bool {
        body.count >= 12 && body.count.isMultiple(of: 6) && sparse(body.suffix(body.count / 2))
    }

    private static func sparse(_ slice: Data) -> Bool {
        slice.withUnsafeBytes { (rgb: UnsafeRawBufferPointer) in
            let pixels = rgb.count / 3
            let last = rgb.count - 3
            let middle = pixels / 2 * 3
            let background = (0..<3).map { channel in
                [rgb[channel], rgb[middle + channel], rgb[last + channel]].sorted()[1]
            }
            var allowance = pixels / 200
            for pos in stride(from: 0, to: rgb.count, by: 3)
                where (0..<3).contains(where: { abs(Int(rgb[pos + $0]) - Int(background[$0])) > 8 }) {
                allowance -= 1
                if allowance < 0 { return false }
            }
            return true
        }
    }

    static func read(_ data: Data, screen: ScreenRect) throws -> Self {
        try read(data, screen: screen, quick: false)
    }

    static func read(_ data: Data, screen: ScreenRect, quick: Bool) throws -> Self {
        try autoreleasepool {
            let image = try ScreenImage(png: data)
            try image.validateMapping(to: screen)
            let request = TaskRecognition.request(quick: quick)
            try VNImageRequestHandler(cgImage: image.image).perform([request])
            var hints: [TaskLine] = []
            let lines = (request.results ?? []).compactMap { item -> TaskLine? in
                guard let top = item.topCandidates(1).first else { return nil }
                let box = item.boundingBox
                let rect = CGRect(x: box.minX * screen.width, y: (1 - box.maxY) * screen.height,
                                  width: box.width * screen.width, height: box.height * screen.height)
                let line = TaskLine(text: top.string, box: rect, confidence: top.confidence)
                if top.confidence >= 0.32 { return line }
                if top.confidence > 0 { hints.append(line) }
                return nil
            }
            var result = try sample(image, screen: screen, lines: lines)
            result.headingHints = hints
            result.fastReading = quick
            return result
        }
    }

    static func bodySample(_ image: ScreenImage, screen: ScreenRect) throws -> Data {
        let crop = CGRect(x: 0.04 * screen.width, y: 0.17 * screen.height,
                          width: 0.92 * screen.width, height: 0.66 * screen.height)
        return try image.rgb(rect: ScreenRect(crop), screen: screen,
                             columns: TaskArrival.width, rows: TaskArrival.height)
    }

    static func sample(_ image: ScreenImage, screen: ScreenRect, lines: [TaskLine]?) throws -> Self {
        let top = CGRect(x: 0.04 * screen.width, y: 0.055 * screen.height,
                         width: 0.92 * screen.width, height: 0.065 * screen.height)
        let header = try image.rgb(rect: ScreenRect(top), screen: screen, columns: 72, rows: 18)
        return try Self(lines: lines ?? [], body: bodySample(image, screen: screen),
                        header: header, height: screen.height,
                        edges: TaskMotion.edges(image, screen: screen),
                        scrollIndicator: TaskScrollIndicator.detect(image, screen: screen), textAvailable: lines != nil)
    }

    /// Ignore the status bar, changing clocks and bottom controls. A header alone
    /// cannot establish progress, and an unchanged blank strip is not an anchor.
    func advanced(from previous: Self) -> Bool {
        Self.difference(body, previous.body) > 0.025
    }

    func sameBody(as previous: Self) -> Bool {
        guard !headerWithoutBody, Self.difference(body, previous.body) < 0.004,
              let low = body.min(), let high = body.max(), Int(high) - Int(low) > 48 else { return false }
        return !TaskProgress.replaced(TaskProgress.content(previous.lines, height: height),
                                      TaskProgress.content(lines, height: height))
    }

    func retainsHeader(of previous: Self) -> Bool {
        let current = lines.filter { $0.box.midY < height * 0.15 && $0.box.midY > height * 0.05 }
        let common = previous.lines.contains { old in
            old.key.count >= 2 && current.contains { new in
                new.key == old.key && abs(old.box.midY - new.box.midY) < 9
                    && abs(old.box.midX - new.box.midX) < 14
            }
        }
        if common { return true }
        guard let low = header.min(), let high = header.max(), Int(high) - Int(low) > 48 else { return false }
        return Self.difference(header, previous.header) < 0.015
    }

    private static func difference(_ lhs: Data, _ rhs: Data) -> Double {
        guard !lhs.isEmpty, lhs.count == rhs.count else { return 1 }
        var changed = 0
        lhs.withUnsafeBytes { (left: UnsafeRawBufferPointer) in
            rhs.withUnsafeBytes { (right: UnsafeRawBufferPointer) in
                for index in left.indices where abs(Int(left[index]) - Int(right[index])) > 21 { changed += 1 }
            }
        }
        return Double(changed) / Double(lhs.count)
    }
}

/// One object per observation. Image loading and OCR are lazy and coalesced even
/// when a search, a condition and a reading step all consult the same screenshot.
final class TaskPage {
    static let refreshInterval: TimeInterval = 2.25
    let frame: TaskFrame
    let result: [String: Any]
    typealias Reader = (Data, ScreenRect) throws -> TaskVision
    private let created = ProcessInfo.processInfo.systemUptime
    var age: Double {
        ProcessInfo.processInfo.systemUptime - min(created, frame.sampledUptime ?? created)
    }
    private let reader: Reader
    let delegated: Bool
    let continuous: Bool
    private let cache: TaskRecognitionCache?
    private lazy var image: Result<Data, Error> = Result {
        guard let path = result["screenshot"] as? String else {
            throw IPhoneUseError("task_image_missing", "Inspect the current screen")
        }
        return try frame.checkedImage(Data(contentsOf: URL(fileURLWithPath: path)))
    }
    private var job: TaskRecognition?
    private func recognition() throws -> TaskRecognition {
        if let job { return job }
        let next = try worker(quick: false, reader: reader)
        job = next
        return next
    }
    private func worker(quick: Bool, reader: @escaping Reader) throws -> TaskRecognition {
        let png = try image.get()
        func create() -> TaskRecognition {
            TaskRecognition(data: png, screen: frame.screen, quick: quick, reader: reader)
        }
        return cache?.job(for: frame, quick: quick, create: create) ?? create()
    }
    private lazy var quickJob = Result {
        try worker(quick: true) {
            try TaskVision.read($0, screen: $1, quick: true)
        }
    }
    private var recognized: TaskVision?
    var latinDocument = false
    var readingSample: TaskVision?
    var bodyUpdated = false
    var lookupSupplemented = false
    var galleryReview: TaskGalleryIndex.Review?
    var priorGalleryBody: Data?
    // Soft keys can disappear before the first character when HID attaches.
    // Both projections describe the same editable search surface.
    var confirmedEcho: TaskSearchAccessory?
    var editingHint: TaskSearchAccessory? { frame.searchHint ?? frame.searchEcho }
    var enteredSearch: TaskElement?
    var enteredSearchBar = false
    lazy var nativeSearch = Result { try resolveSearchField() }
    var controlRestoredAfter: TaskControlLoss?
    private var waited: UInt64 = 0
    private lazy var fallback: Result<TaskVision, Error> = Result {
        let pixels = try ScreenImage(png: image.get())
        try pixels.validateMapping(to: frame.screen)
        return try TaskVision.sample(pixels, screen: frame.screen, lines: nil)
    }

    var waitMilliseconds: Double { Double(waited) / 1_000_000 }

    /// Recording the current page must not start or wait for a new job.
    var availableVision: TaskVision? {
        if let recognized { return recognized }
        if let job, let value = try? job.value(until: .now()) {
            recognized = value
            return value
        }
        return readingSample
    }

    /// Launcher captions need only corroborate existing AX labels. Avoid
    /// putting a full-screen request ahead of the new app's first page.
    func quickCaptions(wait: Double) -> TaskVision? {
        let start = DispatchTime.now()
        defer { waited += DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds }
        return try? quickJob.get().value(until: start + wait)
    }

    /// Motion evidence and the corroboration of an already visible AX title
    /// can use a faster Latin recognizer while the multilingual model loads.
    /// Never cache this as the authoritative image for visual-only targets.
    func supportingVision(wait: Double, latin: Bool) throws -> TaskVision {
        guard latin, recognized == nil else { return try vision(wait: wait) }
        let full = try recognition()
        let start = DispatchTime.now()
        defer { waited += DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds }
        let deadline = start + wait
        if let value = try? full.value(until: start + min(wait, 0.025)) {
            recognized = value
            return value
        }
        let fast = try? quickJob.get().value(until: min(deadline, start + 0.42))
        if let value = try? full.value(until: fast?.lines.isEmpty == false ? .now() : deadline) {
            recognized = value
            return value
        }
        if let fast, !fast.lines.isEmpty { return fast }
        return try fallback.get()
    }

    /// Only wait on a missing observation property. A timeout never poisons later
    /// reads of this page. The pixel crop is identical with and without Vision.
    func vision(wait: Double = 2.5) throws -> TaskVision {
        if let recognized { return recognized }
        let pending = try recognition()
        let start = DispatchTime.now()
        defer { waited += DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds }
        if let value = try? pending.value(until: start + wait) {
            recognized = value
            return value
        }
        return try fallback.get()
    }

    func rankedStarts(swipeUp: Bool) -> [CGPoint] {
        guard let data = try? image.get(), let pixels = try? ScreenImage(png: data) else { return [] }
        return (try? ReadingFootprint.rank(pixels, screen: frame.bounds, swipeUp: swipeUp)) ?? []
    }

    init(_ frame: TaskFrame, result: [String: Any], controller: TaskController? = nil,
         reader: @escaping Reader = TaskVision.read) {
        var snapshot = frame
        if controller != nil, snapshot.applicationSheet == true, snapshot.bundle != nil {
            snapshot.interrupted = false
        }
        self.frame = snapshot
        self.result = result
        self.delegated = controller?.entry == .delegated
        self.continuous = controller != nil
        self.cache = controller?.recognition
        self.reader = reader
    }

    func png() throws -> Data { try image.get() }
    func prefetch() { _ = try? recognition() }
    private(set) lazy var labels: [TaskLine] = {
        frame.elements.compactMap { item in
            guard !item.isEditor, !["key", "keyboard", "secure_text_field", "password_field"].contains(item.role),
                  !item.label.isEmpty else { return nil }
            let text = [item.label, item.value].compactMap { $0 }.joined(separator: " ")
            return TaskLine(text: text, box: item.box)
        }
    }()
}

import Foundation
import Vision

/// Emoji can temporarily hide application AX. Use the system panel's own
/// search heading and return key. No OCR result is used as a touch point.
enum EmojiKeyboard {
    static func detect(_ data: Data) -> NativeKeyboardSession.State? {
        guard let image = CGImageSourceCreateWithData(data as CFData, nil),
              let frame = CGImageSourceCreateImageAtIndex(image, 0, nil) else { return nil }
        let request = recognition()
        request.regionOfInterest = CGRect(x: 0, y: 0, width: 1, height: 0.56)
        try? VNImageRequestHandler(cgImage: frame).perform([request])
        let visible = request.results?.contains {
            let key = text($0)
            return key.contains("searchemoji") || key.contains("搜索表情符号") || key.contains("搜尋表情符號")
        }
        guard visible == true else { return nil }
        return .init(source: .emoji, multiline: false, beneathEmoji: base(frame))
    }

    private static func recognition() -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.minimumTextHeight = 0.004
        return request
    }

    private static func text(_ item: VNRecognizedTextObservation) -> String {
        (item.topCandidates(1).first?.string ?? "").lowercased().filter { !$0.isWhitespace }
    }

    private static func base(_ frame: CGImage) -> KeyboardSource? {
        let row = CGRect(x: 0, y: CGFloat(frame.height) * 0.76,
                         width: CGFloat(frame.width) * 0.22, height: CGFloat(frame.height) * 0.2)
        guard let tile = frame.cropping(to: row),
              let context = CGContext(data: nil, width: tile.width * 3, height: tile.height * 3,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(tile, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        guard let crop = context.makeImage() else { return nil }
        let request = recognition()
        try? VNImageRequestHandler(cgImage: crop).perform([request])
        for item in request.results ?? [] where item.boundingBox.midX < 0.55 {
            // The caption names the next available keyboard, not the one beneath the panel.
            let label = text(item)
            if label.contains("abc") { return .pinyin }
            if label.contains("拼音") { return .latin }
        }
        return nil
    }
}

import Foundation

public enum TextInput {
    static let maximumBytes = 4096

    // A shifted keyboard character can require three paced HID reports.
    // Reserve transport time for long explicit key sequences as well as release.
    static func commandTimeout(for operation: String, fields: [String: Any]) -> TimeInterval {
        guard ["type", "type-with-method", "type-with-caret"].contains(operation),
              let text = fields["text"] as? String, text.utf8.count <= maximumBytes,
              !["paste", "touch-paste"].contains(fields["textMethod"] as? String ?? "") else { return 75 }
        if fields["textMethod"] as? String == "keys" { return max(75, 30 + Double(text.utf8.count) * 0.1) }
        // Auto may require spelling, candidate pages and input-source changes.
        // Reserve socket time, without sleeping or extending the task deadline.
        let work = text.reduce(0.0) { $0 + ($1.isASCII ? 0.25 : 3) }
        return max(75, 50 + work)
    }

    public static func read(from input: FileHandle) throws -> String {
        var data = Data()
        // Read one byte beyond the limit so oversized streams fail without waiting for EOF.
        while let chunk = try input.read(upToCount: maximumBytes + 1 - data.count), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= maximumBytes else {
                throw IPhoneUseError("invalid_text", "Text exceeds 4096 UTF-8 bytes")
            }
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw IPhoneUseError("invalid_text", "stdin must contain valid UTF-8 text")
        }
        return text
    }
}

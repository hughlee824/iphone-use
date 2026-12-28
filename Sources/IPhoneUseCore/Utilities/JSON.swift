import Foundation

public func jsonData(_ object: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
}

// Standard AX snapshots are read as objects. Only their node arrays need ordering.
// Keep deterministic encoding for Runner, receipts and bytewise comparisons.
func observationSnapshotData(_ object: [String: Any], metadata: [String: Any]) throws -> Data {
    guard metadata["backend"] as? String == "apple-native" else { return try jsonData(object) }
    return try JSONSerialization.data(withJSONObject: object, options: .withoutEscapingSlashes)
}

func jsonObject(_ data: Data) throws -> [String: Any] {
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw IPhoneUseError("invalid_message", "Expected a JSON object")
    }
    return object
}

func saveJSON(_ object: [String: Any], to url: URL) throws {
    try jsonData(object).write(to: url, options: .atomic)
}

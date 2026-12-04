import Foundation

// Per input, retain only the identity and ordering of live reads, never the lock state.
struct NativeInputState {
    private var lockdown: UUID?
    private var lastSequence = 0

    mutating func validate(_ result: [String: Any]) throws -> NativeDisplay {
        guard NativeCaptureChecks.isUnlocked(result),
            let raw = result["lockdownGeneration"] as? String, let generation = UUID(uuidString: raw),
            lockdown == nil || lockdown == generation,
            let sequence = Self.readSequence(result["lockReadSequence"]), sequence > lastSequence,
            let facts = result["display"] as? [String: Any] else { throw NativeInputFrames.stale }
        let live = try NativeDisplay(facts)
        guard live.backlightOn else { throw NativeInputFrames.stale }
        lockdown = generation
        lastSequence = sequence
        return live
    }

    // Both JSON booleans and whole-valued floats can bridge to Int.
    private static func readSequence(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: number.objCType))
        else { return nil }
        return number as? Int
    }
}

import Foundation

/// A pasted value is never IME keystrokes, even when there is no backup to finish.
struct KeyboardPasteReceipt {
    let finishTransaction: String?

    static func replacesOriginal(_ paste: [String: Any]) -> Bool {
        paste["policy"] as? String == NativeTextPasteboard.Policy.replace.rawValue
            && paste["restorePending"] as? Bool == false
    }

    init?(_ paste: [String: Any], source: String) {
        let direct = Self.replacesOriginal(paste)
        guard direct || paste["restorePending"] as? Bool == true,
              paste["writeUncertain"] as? Bool == false, paste["ownershipConfirmed"] as? Bool == true,
              paste["sourceObservationID"] as? String == source,
              let token = paste["transactionID"] as? String, UUID(uuidString: token) != nil else { return nil }
        finishTransaction = direct ? nil : token
    }
}

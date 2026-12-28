import IPhoneUseRunnerSupport
import Foundation

extension ActionRequest {
    var searchResult: (visualChoice: Bool, view: TaskResultView?) {
        guard request["includeTaskFrame"] as? Bool == true else { return (false, nil) }
        if request["taskVisualChoice"] as? Bool == true {
            // Retain the older structural receipt when the caller did not
            // supply a private lease for an evidence-only image.
            let id = request["taskReviewLease"] as? String
            return (true, id.flatMap { UUID(uuidString: $0) == nil ? nil : .choice($0) })
        }
        return (false, request["taskResultControls"] as? Bool == true ? .controls : nil)
    }

    var delegatedSearchEdit: Bool {
        operation == "type" && allowScreenText && request["taskSearchEdit"] as? Bool == true
            && request["includeTaskFrame"] as? Bool == true
            && (request["expectedText"] is String || request["toolbarSearchText"] is String)
    }

    var pinyinSpelling: Bool {
        request["taskSearchSpelling"] as? Bool == true && request["textMethod"] as? String == "keys"
            && request["taskSearchCandidate"] == nil
    }

    var searchRefinement: Bool {
        request["taskSearchRefinement"] as? Bool == true && request["toolbarSearchText"] is String
    }

    func candidateSelection(_ reference: ObservationReference) throws -> SystemKeyboard.Choice? {
        guard let raw = request["taskSearchCandidate"] else { return nil }
        guard delegatedSearchEdit, request["textMethod"] as? String == "keys",
              request["mode"] as? String == "insert", request["fieldRect"] == nil,
              let word = TaskPlan.text(raw), let key = request["text"] as? String,
              key.utf8.count == 1, let byte = key.utf8.first, byte == 32 || (49...57).contains(byte),
              let marked = (request["expectedText"] ?? request["toolbarSearchText"]) as? String,
              !marked.isEmpty, (request["toolbarSearchText"] != nil) == (reference.node == nil)
        else { throw TaskPlan.invalid }
        return SystemKeyboard.Choice(key: key, word: word)
    }

    func toolbarValue(_ reference: ObservationReference, touchPaste: Bool) throws -> String? {
        guard let raw = request["toolbarSearchText"] else { return nil }
        guard operation == "type", allowScreenText, !touchPaste, request["expectedText"] == nil,
              request["includeTaskFrame"] as? Bool == true, request["fieldRect"] == nil, reference.node == nil,
              let value = raw as? String, value.isEmpty || TaskPlan.text(value) != nil,
              TaskPlan.text(request["text"]) != nil
                || (request["taskSearchCandidate"] != nil && request["text"] as? String == " "),
              request["mode"] as? String == (value.isEmpty || request["taskSearchCandidate"] != nil
                                             ? "insert" : "replace") else { throw TaskPlan.invalid }
        return value
    }

    func validateExpectation(_ expectedText: String?, touchPaste: Bool, submission: Bool) throws {
        if submission {
            guard allowScreenText, operation == "press", request["key"] as? String == "return",
                  request["includeTaskFrame"] as? Bool == true, TaskPlan.text(expectedText) != nil,
                  request["fieldRect"] == nil,
                  try ObservationReference(request["reference"] as? String ?? "").node == nil else {
                throw TaskPlan.invalid
            }
        } else if request["expectedText"] != nil {
            guard operation == "type", allowScreenText, !touchPaste, expectedText != nil,
                try ObservationReference(request["reference"] as? String ?? "").node != nil else {
                throw IPhoneUseError("invalid_batch", "An expected value requires a Standard editor")
            }
        }
    }

    func textFields(reference: ObservationReference, touchPaste: Bool, fields: inout [String: Any]) throws {
        if operation == "type" {
            let modes = ["insert", "replace", "append"]
            guard let mode = request["mode"] as? String, modes.contains(mode) else {
                throw IPhoneUseError("invalid_input_mode", "Choose --mode insert, replace or append")
            }
            if !allowScreenText && !touchPaste && mode != "insert" {
                throw IPhoneUseError(
                    "explicit_edit_required",
                    "Runner type only inserts into existing focus. Use focus, observe, explicit editing keys, "
                        + "clear, observe, then type. Append must never clear or rewrite the field.")
            }
            let allowNewlines =
                touchPaste || !allowScreenText
                || request["textMethod"] as? String != "keys"
            guard let text = request["text"] as? String, text.utf8.count <= TextInput.maximumBytes,
                mode == "replace" || !text.isEmpty,
                text.unicodeScalars.allSatisfy({ scalar in
                    let value = scalar.value
                    if allowNewlines && (value == 10 || ((allowScreenText || touchPaste) && value == 13)) {
                        return true
                    }
                    return value >= 32 && value != 127 && value != 133 && value != 0x2028 && value != 0x2029
                        && !(0xF700...0xF8FF).contains(value)
                })
            else {
                throw IPhoneUseError(
                    "invalid_text",
                    """
                    Use up to 4096 UTF-8 bytes without control keys; LF requires a Runner text_view or\
                     clipboard method; CR/CRLF require native auto/paste or touch-paste, and only replace\
                     accepts empty text
                    """
                )
            }
            fields["mode"] = mode; fields["text"] = text
            fields["textMethod"] = request["textMethod"]
        }
    }

    func pressFields(reference: ObservationReference, fields: inout [String: Any]) throws {
        if operation == "press" {
            if !allowScreenText, request["key"] as? String == "escape" {
                throw IPhoneUseError(
                    "unsupported_key", "Runner Escape has not passed device validation; no input was sent")
            }
            let supported =
                allowScreenText
                ? (reference.node == nil ? NativePressKey.allCases.map(\.rawValue) : ["return"])
                : RunnerPressKey.allCases.map(\.rawValue)
            guard let key = request["key"] as? String, supported.contains(key) else {
                throw IPhoneUseError("invalid_key", "Use --key " + supported.joined(separator: ", "))
            }
            fields["key"] = key
        }
    }

    func textRegion(reference: ObservationReference) throws -> ScreenRect? {
        if let raw = request["fieldRect"] {
            guard allowScreenText, ["type", "press"].contains(operation), reference.node == nil,
                let value = raw as? String
            else {
                throw IPhoneUseError(
                    "invalid_text_region", "--field-rect applies only to native type or press oN")
            }
            let parts = value.split(separator: ",", omittingEmptySubsequences: false)
            let numbers = parts.compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == 4, numbers.count == 4, numbers.allSatisfy(\.isFinite) else {
                throw IPhoneUseError(
                    "invalid_text_region", "Use --field-rect x,y,width,height in screenshot screen points")
            }
            let rect = ScreenRect(CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]))
            guard numbers[2] > 0, numbers[3] > 0, rect.valid else {
                throw IPhoneUseError("invalid_text_region", "Text field width and height must be positive")
            }
            return rect
        } else {
            return nil
        }
    }

    func caretRegion(reference: ObservationReference, textRegion: ScreenRect?) throws -> ScreenRect? {
        if let raw = request["caretRect"] {
            guard allowScreenText, ["type", "press"].contains(operation), reference.node == nil,
                let field = textRegion, let value = raw as? String
            else {
                throw IPhoneUseError(
                    "invalid_caret_region", "--caret-rect requires native type/press oN with --field-rect")
            }
            let parts = value.split(separator: ",", omittingEmptySubsequences: false)
            let coordinates = parts.compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == 4, coordinates.count == 4, coordinates.allSatisfy(\.isFinite),
                coordinates[2] > 0,
                coordinates[2] <= 4,
                (8...80).contains(coordinates[3]), coordinates[3] >= coordinates[2] * 3
            else {
                throw IPhoneUseError(
                    "invalid_caret_region",
                    "Use one narrow caret x,y,width,height (width <=4, height 8...80 screen points)")
            }
            let rect = ScreenRect(
                CGRect(x: coordinates[0], y: coordinates[1], width: coordinates[2], height: coordinates[3]))
            guard rect.valid, field.cgRect.contains(rect.cgRect) else {
                throw IPhoneUseError("invalid_caret_region", "Caret must be inside the complete input field")
            }
            return rect
        } else {
            return nil
        }
    }

    func ignoredRegion(reference: ObservationReference, coordinate: Bool, textRegion: ScreenRect?) throws
        -> ScreenRect? {
        if let raw = request["ignoreRect"] {
            let gesture =
                coordinate && ["tap", "double-tap", "long-press", "pinch", "swipe"].contains(operation)
            let nativeText =
                allowScreenText && reference.node == nil && ["type", "press"].contains(operation)
                && textRegion != nil
            guard gesture || nativeText, let value = raw as? String else {
                throw IPhoneUseError(
                    "invalid_ignored_region",
                    "--ignore-rect requires a screenshot coordinate gesture or native type/press with --field-rect"
                )
            }
            let parts = value.split(separator: ",", omittingEmptySubsequences: false)
            let values = parts.compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == 4, values.count == 4, values.allSatisfy(\.isFinite), values[2] > 0,
                values[3] > 0
            else {
                throw IPhoneUseError(
                    "invalid_ignored_region", "Use --ignore-rect x,y,width,height in screenshot screen points"
                )
            }
            return ScreenRect(CGRect(x: values[0], y: values[1], width: values[2], height: values[3]))
        } else {
            return nil
        }
    }
}

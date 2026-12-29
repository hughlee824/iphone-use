import Foundation

enum NativeTextInput {
    case keyboard([[UInt8]])
    case composition(KeyboardTextPlan)
    case pasteboard(String)
    case clear

    init(text: String, mode: String, method: String = "auto") throws {
        guard ["auto", "keys", "paste"].contains(method) else {
            throw IPhoneUseError("invalid_text_method", "Use --method auto, keys or paste")
        }
        _ = try NativeKeyboard.editingKeys(mode: mode)
        if text.isEmpty, mode == "replace" { self = .clear; return }
        guard !text.isEmpty, text.utf8.count <= TextInput.maximumBytes,
            text.unicodeScalars.allSatisfy({
                let value = $0.value
                if method != "keys" && (value == 10 || value == 13) { return true }
                return value >= 32 && !(127...159).contains(value) && value != 0x2028 && value != 0x2029
                    && !(0xF700...0xF8FF).contains(value)
            })
        else {
            throw IPhoneUseError(
                "native_text_unsupported",
                "Use 1...4096 UTF-8 bytes without control keys; LF/CR require auto or paste")
        }
        // Initial route only. Auto can switch to a keyboard plan when the native editor and layout are known.
        if method == "keys" || (method == "auto" && text.utf8.allSatisfy({ (32...126).contains($0) })) {
            self = .keyboard(try NativeKeyboard.keys(for: text, mode: "insert"))
        } else {
            self = .pasteboard(text)
        }
    }
    var usesPasteboard: Bool { if case .pasteboard = self { return true }; return false }

    // Resolve auto only after focus, before any clipboard transaction or editing
    // shortcut. Explicit methods never need a layout lookup.
    func keyboardPlan(for text: String, method: String?, using layout: () -> SystemKeyboard.Layout)
        -> KeyboardTextPlan? {
        guard !text.isEmpty, method == nil || method == "auto" else { return nil }
        let current = layout()
        guard current.pinyin || (current.lineBreak && text.contains("\n")),
              let plan = KeyboardTextPlan(text, layout: current) else { return nil }
        if case .keyboard = self, plan.pieces.count == 1, case .keys = plan.pieces.first { return nil }
        return plan
    }
}

// Current observations are comparison baselines. Agent thinking time is not an
// input lease: validate the same baseline again within bounded host-side phases.
struct NativeInputTiming {
    enum Policy { case coordinateGesture, keyboard }
    private static let focusLifetime = 0.5
    let observationAgeSeconds: TimeInterval
    let dispatchDeadline: TimeInterval
    let policy: Policy
    private var finalCaptureBudget: NativeCaptureBudget?
    private var capturePhases = 0

    init(captured: TimeInterval, now: TimeInterval, policy: Policy) throws {
        guard captured.isFinite, now.isFinite, captured >= 0, captured <= now else {
            throw ActionFailure(
                code: "stale_observation",
                description: "Observation time is invalid or expired; observe again before input",
                possiblyExecuted: false, requiresObservation: true)
        }
        self.policy = policy
        dispatchDeadline = now + 30
        observationAgeSeconds = now - captured
    }

    mutating func captureBudget(now: TimeInterval) throws -> NativeCaptureBudget {
        guard now.isFinite, now < dispatchDeadline, capturePhases < (policy == .keyboard ? 2 : 1) else {
            throw IPhoneUseError(
                "input_preflight_timeout", "Input preparation expired or exhausted its capture phases")
        }
        capturePhases += 1
        let budget = NativeCaptureBudget(requestDeadline: dispatchDeadline)
        finalCaptureBudget = budget
        return budget
    }

    // Only a successful read that aged out inside this very same phase can be refreshed.
    // Missing timestamps, a reset clock or an expired request must fail closed.
    func needsFreshFocus(_ budget: NativeCaptureBudget, now: TimeInterval, direct: Bool = false) -> Bool {
        guard policy == .keyboard, direct || capturePhases == 2, budget === finalCaptureBudget,
              budget.validationSource == NativeCaptureBudget.focusSource,
              let start = budget.validationStartedAt, let cutoff = budget.focusCheckUptime,
              now.isFinite, cutoff >= start, cutoff <= now, now < budget.deadline else { return false }
        return now - cutoff > Self.focusLifetime
    }

    func checkBeforeDispatch(now: TimeInterval, direct: Bool = false) throws {
        // Clipboard ownership checks also consume the final validation's lifetime.
        guard let budget = finalCaptureBudget, budget.validationStartedAt != nil, now.isFinite,
            now < budget.deadline
        else {
            throw ActionFailure(
                code: "stale_observation",
                description: "Input validation deadline expired; observe again before input",
                possiblyExecuted: false, requiresObservation: true, result: ["inputTiming": result])
        }
        if budget.validationSource == NativeCaptureBudget.focusSource {
            guard let cutoff = budget.focusCheckUptime, let start = budget.validationStartedAt,
                cutoff >= start, cutoff <= now, direct || now - cutoff <= Self.focusLifetime else {
                throw ActionFailure(
                    code: "native_keyboard_focus_unverified",
                    description: "Editor focus evidence expired; observe again before input",
                    possiblyExecuted: false, requiresObservation: true, result: ["inputTiming": result])
            }
        }
    }

    var result: [String: Any] {
        [
            "policy": "current_observation_revalidation",
            "observationAgeAtAdmissionSeconds": observationAgeSeconds,
            "preflightBudgetSeconds": 8,
            "requestBudgetSeconds": 30,
            "preflightBudgetStartsAt": finalCaptureBudget?.validationSource ?? "apple_png_request",
            "capturePhases": capturePhases
        ]
    }
}

// One preparation/capture phase. Validation starts before requesting pixels;
// associated geometry and target checks must finish within the same lifetime.
final class NativeCaptureBudget {
    enum Purpose { case input, observation }
    let requestDeadline: TimeInterval
    let purpose: Purpose
    let noteDisplay: ((NativeDisplay) -> Void)?
    let screenshotStartDeadline: TimeInterval?
    static let focusSource = "ax_focus_request"
    // Timestamp immediately before the responder read, not when its reply arrived.
    var focusCheckUptime: TimeInterval?
    private(set) var validationSource: String?
    private(set) var validationStartedAt: TimeInterval?
    var deadline: TimeInterval {
        purpose == .input
            ? min(requestDeadline, validationStartedAt.map { $0 + 8 } ?? requestDeadline) : requestDeadline
    }

    init(requestDeadline: TimeInterval, purpose: Purpose = .input, screenshotStartDeadline: TimeInterval? = nil,
         noteDisplay: ((NativeDisplay) -> Void)? = nil) {
        self.noteDisplay = noteDisplay
        self.screenshotStartDeadline = screenshotStartDeadline
        self.requestDeadline = requestDeadline
        self.purpose = purpose
    }

    func check(now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws {
        guard now.isFinite, requestDeadline.isFinite, now < deadline else {
            if purpose == .observation {
                throw IPhoneUseError("capture_timeout", "Observation exceeded its capture deadline")
            }
            throw IPhoneUseError(
                "input_preflight_timeout",
                validationStartedAt == nil
                    ? "Input preparation exceeded the request deadline"
                    : "Input frame validation exceeded its dispatch deadline")
        }
    }

    @discardableResult
    func beginValidation(now: TimeInterval = ProcessInfo.processInfo.systemUptime, source: String = "apple_png_request")
        throws -> TimeInterval {
        try check(now: now)
        // A second call can never extend a frame's lifetime.
        if validationStartedAt == nil { validationStartedAt = now; validationSource = source }
        return deadline
    }
}

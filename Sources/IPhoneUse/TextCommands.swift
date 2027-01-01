import ArgumentParser
import IPhoneUseCore
import Foundation

struct TextComparisonOptions: ParsableArguments {
    @Option(
        help:
            """
            Optional visual comparison for Standard type or press on oN. Supply the visible field rectangle as\
             x,y,width,height in screen points. Omit to send directly, including in landscape.
            """
    ) var fieldRect: String?
    @Option(
        help:
            """
            Native only: visually confirmed visible caret x,y,width,height in the referenced oN, inside\
             --field-rect. Width <=4, height 8...80 points. Excludes those fixed pixels from comparison for\
             this action; no color or opacity inference, never reused after editing.
            """
    ) var caretRect: String?
    @Option(
        help:
            """
            Native type/press with --field-rect only: exclude one video/animation rectangle x,y,width,height\
             outside the complete field, at most 25% of screen. This action only.
            """
    ) var ignoreRect: String?

    func add(to fields: inout [String: Any]) {
        if let fieldRect { fields["fieldRect"] = fieldRect }
        if let caretRect { fields["caretRect"] = caretRect }
        if let ignoreRect { fields["ignoreRect"] = ignoreRect }
    }
}

struct TypeText: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "type",
        abstract: "Type once in a Standard editor or insert into a focused Runner element.")
    @OptionGroup var options: SessionOptions
    @OptionGroup var observation: ActionObservationOptions
    @Argument(
        help:
            """
            Standard sends oN input to the system keyboard, even with partial or missing AX. To address a\
             specific editor, use its current oN:eN. This may tap the editor before typing. Runner requires\
             a focused oN:eN (text_view for multiline). Touch-paste uses oN without rectangles in either mode.
            """
    ) var reference: String
    @Option(
        help:
            """
            Standard supports insert at the selection, replace for the entire field and append at document end.\
             Verify the contents and permission to overwrite the entire field before replacing.
            To clear the entire field in Standard, prefer --mode replace --text "" in one call.\
             This selects all and deletes the text. Verify the field is empty in the returned observation.
            Runner supports insert only. For replacement use select-all, observe, clear, observe, type.\
             For append use end, observe, type.
            """
    ) var mode: String = "insert"
    @Option(
        help:
            """
            Literal text up to 4096 UTF-8 bytes; Runner text_view accepts LF; native auto/paste accepts LF/CR,\
             other control keys are unsupported. Pass an explicit empty string only for Standard replace.
            """
    ) var text: String?
    @Option(
        help:
            """
            Both modes: touch-paste only stages literal text, without keyboard events; use oN and --mode\
             insert, then long-press/tap the visible Paste menu and text-finish after verification. Standard\
             only: auto prefers the virtual keyboard and can switch and restore system layouts. Whole-field\
             replacement can use AX plus a real keystroke with limited undo. Fallback paste replaces the\
             device clipboard and leaves the new text there\
             by default. Set IPHONE_USE_PRESERVE_CLIPBOARD=1 before starting the host to request restoration.\
             keys sends US-mapped printable ASCII through the active layout. paste inserts literal text via the\
             device clipboard (up to 4096 UTF-8 bytes).
            """
    ) var method: String?
    @OptionGroup var comparison: TextComparisonOptions
    @Flag(help: "Read UTF-8 text from stdin until EOF, up to 4096 bytes. No trimming; use instead of --text.")
    var stdin = false

    mutating func validate() throws {
        guard (text != nil) != stdin else { throw ValidationError("Choose exactly one of --text or --stdin") }
    }

    mutating func run() throws {
        let session = try options.requiredSession()
        try outputAction(
            session: session, observe: observation.observe, agentOutput: observation.output.agentOutput,
            evidenceDir: options.evidence.directory
        ) {
            let value: String
            do { value = try stdin ? TextInput.read(from: .standardInput) : text! } catch {
                return [
                    "session": session, "ok": false, "outcome": "not_dispatched",
                    "error": [
                        "code": (error as? IPhoneUseError)?.code ?? "stdin_read_failed",
                        "message": String(describing: error)
                    ]
                ]
            }
            var fields: [String: Any] = ["reference": reference, "mode": mode, "text": value]
            comparison.add(to: &fields)
            if let method { fields["textMethod"] = method }
            // Old hosts ignore unknown type fields. A distinct operation makes
            // explicit method selection fail closed instead of silently using keys.
            return try SessionClient.call(
                session: session,
                operation: comparison.caretRect != nil
                    ? "type-with-caret" : (method == nil ? "type" : "type-with-method"),
                fields: fields)
        }
    }
}

struct TextPrepare: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "text-prepare",
        abstract:
            """
            Prepare this native session's keyboard without input or clipboard access, then capture a new\
             screenshot. Inspect it before typing or Return.
            """
    )
    @Flag(help: "Compatibility option. Standard mode registers its USB/RSD keyboard by default.")
    var rsdKeyboard = false
    @OptionGroup var options: SessionOptions
    @OptionGroup var presentation: AgentOutputOptions
    @Option(
        help: """
            Complete native input field x,y,width,height in screen points; capture a new Apple PNG text\
             observation.
            """
    ) var fieldRect: String?
    @Option(help: "Video rectangle outside the complete field, at most 25% of screen; requires --field-rect.")
    var ignoreRect: String?
    mutating func run() throws {
        let session = try options.requiredSession()
        try output(agentOutput: presentation.agentOutput, evidenceDir: options.evidence.directory) {
            guard fieldRect != nil || ignoreRect == nil else {
                throw ValidationError("--ignore-rect requires --field-rect")
            }
            var fields: [String: Any] = [:]
            if let fieldRect { fields["fieldRect"] = fieldRect }
            if let ignoreRect { fields["ignoreRect"] = ignoreRect }
            // Old hosts must reject the scoped request, not silently skip stability checks.
            return try SessionClient.call(
                session: session, operation: rsdKeyboard ? "text-prepare-rsd"
                    : (fieldRect == nil ? "text-prepare" : "text-prepare-scoped"),
                fields: fields)
        }
    }
}

struct TextFinish: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "text-finish",
        abstract:
            """
            After verifying the result, finish touch-paste or restore an opted-in clipboard backup.\
             Standard keyboard paste with restorePending=false needs no text-finish.
            """
    )
    @OptionGroup var options: SessionOptions
    @OptionGroup var presentation: AgentOutputOptions
    @Argument(
        help:
            "Current screenshot oN captured after the text action; confirms that you have checked its result."
    )
    var reference: String
    @Option(
        help:
            """
            Pending result.pasteboard.transactionID returned by type, or status.touchPaste.transactionID for\
             touch-paste.
            """
    ) var transaction: String

    mutating func run() throws {
        let session = try options.requiredSession()
        try output(agentOutput: presentation.agentOutput, evidenceDir: options.evidence.directory) {
            try SessionClient.call(
                session: session, operation: "text-finish",
                fields: ["reference": reference, "transaction": transaction]
            )
        }
    }
}

struct Press: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Send an explicit key to the existing keyboard focus.")
    @OptionGroup var options: SessionOptions
    @OptionGroup var observation: ActionObservationOptions
    @Argument(
        help:
            """
            Standard sends one key to the current keyboard using oN or oN:eN without a focus tap. Runner\
             requires the focused element. Return can submit, search, or insert a newline depending on the app.
            """
    ) var reference: String
    @Option(
        help: "Keys: return, backspace, arrows, tab, shift-tab. Runner adds select-all, end; native adds escape."
    )
    var key: String
    @OptionGroup var comparison: TextComparisonOptions

    mutating func run() throws {
        let session = try options.requiredSession()
        var fields: [String: Any] = ["reference": reference, "key": key]
        comparison.add(to: &fields)
        try outputAction(
            session: session, observe: observation.observe, agentOutput: observation.output.agentOutput,
            evidenceDir: options.evidence.directory
        ) {
            try SessionClient.call(
                session: session, operation: comparison.caretRect == nil ? "press" : "press-with-caret", fields: fields)
        }
    }
}

struct Focus: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Focus one Runner input; inspect the new observation.")
    @OptionGroup var options: SessionOptions
    @OptionGroup var observation: ActionObservationOptions
    @Argument(help: "Current Runner input element reference.") var reference: String
    mutating func run() throws {
        let session = try options.requiredSession()
        try outputAction(
            session: session, observe: observation.observe, agentOutput: observation.output.agentOutput,
            evidenceDir: options.evidence.directory) {
            try SessionClient.call(session: session, operation: "focus", fields: ["reference": reference])
        }
    }
}

struct Clear: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Delete a visually confirmed selection once in Runner.",
        discussion: """
            To clear an entire field in Standard, verify its contents and permission to erase them,\
             then prefer type with --mode replace --text "".
            """)
    @OptionGroup var options: SessionOptions
    @OptionGroup var observation: ActionObservationOptions
    @Argument(help: "Focused Runner input. First press select-all, observe and check selection. No implicit selection.")
    var reference: String
    mutating func run() throws {
        let session = try options.requiredSession()
        try outputAction(
            session: session, observe: observation.observe, agentOutput: observation.output.agentOutput,
            evidenceDir: options.evidence.directory) {
            try SessionClient.call(session: session, operation: "clear", fields: ["reference": reference])
        }
    }
}

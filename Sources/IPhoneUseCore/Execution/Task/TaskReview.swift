import Foundation

/// Unlike a legacy empty plan, a finished review explicitly distinguishes a
/// supported answer from a blocker. Only evidence actually delivered can count.
enum TaskReview {
    enum Outcome: String { case act, answer, blocked, proceed }
    enum Replacement: String {
        case first, all, insert

        func retained<Step>(from pending: [Step]) -> ArraySlice<Step> {
            switch self {
            case .first: return pending.dropFirst()
            case .all: return []
            case .insert: return pending[...]
            }
        }
    }

    // Send the guide once when this thread first sees evidence. Keep
    // untrusted UI data in its own JSON record after the fixed protocol.
    static let guide = CodexDecision.operationRules(continuous: true) + "\n" + """
    Review. Retain priorEvidence, updates replace IDs. Images in order, currentImage last.
    Reuse imageAlreadyProvided and sameImageAs in this thread. queryViews links searches to images.
    Compare actual earlierImages. Use visible order top down, then left to right. AX may interleave
    columns. matchedIdentifiers are hints only. Report visible names. Only current controls are live.
    Answer in the user's language in note with supporting observation IDs in sources. Check every
    requested fact. No guesses from suggestions, loading, clipped rows or dispatch. For absence cite
    an explicit response or complete relevant results. emptySearchBeforeInput marks the blank editor.
    If blocked say why. Both use steps=[]. readOnly or archivedOnly: no actions.
    A read stop alone proves nothing. Use earlier headers, rows in list_preview and first prose in
    passage_preview. section_entry may open details. Compare fromOpening (heading), firstBody,
    intervening text and tail. stationary_body and short_scroll are clues only. Return for a specific
    gap. Once covered, answer. One example needs one supported fact.
    Honor scope, prerequisites and prompts. For proposedSteps inspect only the starting page and scope.
    Approve via proceed, empty steps/note and currentImage as sole source, or correct/block.
    decisionFeedback concerns unsent proposals. Keep issued actions. Never repeat a failed approach.
    act: short reason, up to 8 steps. replace first substitutes first remaining step, insert runs before
    it, all replaces remainder. Avoid duplicates. navigate opens the heading and saves initial rows.
    Don't seek nested labels outside. First step only: select oN:eN for identical live labels, point
    with visible caption and center x,y in screenPoints for incomplete AX (never generic icons), or
    refresh for loading or mismatch. For visualChoice replace the pending choice with choose using
    one distinctive visible title or point at its caption. Keep the remaining read. Refresh
    alone for a loading image. With mediaPane use gallery directly, even if the page number faded.
    Check searchControls and scope. Keep pending query after entering scope. Use literal goal phrases
    in order. Never redo issuedSearches. For enteredQueries resume submission only in a matching editor.
    queryContinuation: keys sent. Use query with original target to finish IME selection or correct
    text in place if canCorrectSpelling. After clearIssued resume the same query in the cleared editor.
    Never append again, tap app suggestions or submit raw spelling.
    Live results can arrive with keys visible. searchEvidence is a hint. If only editor changed, refresh.
    Check ordered results and explicit conditions. For details inspect earliest eligible candidate.
    An incomplete preview cannot disqualify it. choose shortest unique title fragment, terms only to
    disambiguate. Keep pending reads or add one for missing details. With galleryAfterChoice and no
    remaining steps choose alone. Otherwise batch choose and gallery for multi-image reading.
    Count the opening image. Gallery limit counts advances left.
    Step fields op, text, values (null for simple title, otherwise group arguments there). For read
    use text=null, values with terms, limit, direction, minimum, section, opening. First prose uses
    opening=true, terms=[], section=false. Else opening=false. minimum>1 only for one repeated literal.
    """ + "\n"

    static func schema(for input: TaskReply) -> TaskReply {
        let readOnly = input["readOnly"] as? Bool == true
        let proposal = input["proposedSteps"] != nil
        let singleChoice = !proposal && input["galleryAfterChoice"] != nil && input["obstacle"] == nil &&
            (input["remaining"] as? [TaskReply])?.isEmpty == true && input["decisionFeedback"] == nil
        return schema(canProceed: proposal, readOnly: readOnly, singleChoice: singleChoice)
    }

    static func schema(canProceed: Bool, readOnly: Bool = false, singleChoice: Bool = false) -> TaskReply {
        var schema = CodexDecision.makeSchema(selection: true, singleChoice: singleChoice)
        var fields = schema["properties"] as? TaskReply ?? [:]
        let outcomes = readOnly ? ["answer", "blocked"] :
            ["act", "answer", "blocked"] + (canProceed ? ["proceed"] : [])
        if var steps = fields["steps"] as? TaskReply {
            steps["maxItems"] = readOnly ? 0 : singleChoice ? 1 : 8
            fields["steps"] = steps
        }
        fields["outcome"] = ["type": "string", "enum": outcomes] as TaskReply
        fields["replace"] = ["type": "string", "enum": ["first", "all", "insert"]] as TaskReply
        fields["sources"] = ["type": "array", "items": ["type": "string"]] as TaskReply
        schema["properties"] = fields
        schema["required"] = fields.keys.sorted()
        return schema
    }

    /// A format error sends no input. Distinguish an explicit refusal from
    /// a proposal or citation which the same thread can repair.
    static func decode(_ raw: String, delivered: Set<String>) throws -> TaskDecision {
        do {
            return try parse(raw, delivered: delivered)
        } catch {
            guard raw.utf8.count <= 65_536 else { throw error }
            let fields = try? jsonObject(Data(raw.utf8))
            if fields?["outcome"] as? String == "blocked" { throw error }
            throw IPhoneUseError("task_bad_review", "The proposed correction was not executable")
        }
    }

    static func parse(_ raw: String, delivered: Set<String>) throws -> TaskDecision {
        guard raw.utf8.count <= 65_536, var fields = try? jsonObject(Data(raw.utf8)), fields.count == 5,
              let result = Outcome(rawValue: fields.removeValue(forKey: "outcome") as? String ?? ""),
              let replace = Replacement(rawValue: fields.removeValue(forKey: "replace") as? String ?? ""),
              let sources = fields.removeValue(forKey: "sources") as? [String], sources.count <= 48,
              Set(sources).isSubset(of: delivered) else { throw TaskPlan.invalid }
        guard let body = String(data: try jsonData(fields), encoding: .utf8) else { throw TaskPlan.invalid }
        var decision = try CodexDecision.parse(body, selection: true)
        let hasNote = !decision.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard (result == .act) == !decision.steps.isEmpty,
              result == .act || result == .proceed || hasNote,
              result != .proceed || sources.count == 1,
              result != .answer || !sources.isEmpty else { throw TaskPlan.invalid }
        decision.outcome = result
        decision.replace = replace
        decision.sources = sources
        return decision
    }
}

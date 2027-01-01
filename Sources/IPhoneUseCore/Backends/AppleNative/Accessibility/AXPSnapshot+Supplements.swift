import Foundation

extension AXPSnapshot {
    // Live focus verification also reads this snapshot without going through AXPObservation.
    var hasPartialCandidates: Bool {
        guard let coverage = collection["visibilityCoverage"] as? String else { return false }
        return coverage != "semantic_candidates"
    }

    // An unusable list is distinct from a successful enumeration of zero candidates.
    private static func structureOnly(_ payload: [String: Any], nodes: [AXNode]) throws -> [String: Any] {
        guard let reason = PartialAXReason(payload),
            payload["candidateCount"] is NSNull, payload["duplicateCandidateCount"] == nil,
            integer(payload["keyboardBatchedCandidateCount"], maximum: 0) == 0,
            let supplements = payload["supplementalElements"] as? [Any], supplements.isEmpty,
            payload["keyboardWindowProbed"] == nil, payload["keyboardWindowMatchedCount"] == nil,
            payload["omittedSupplementalCandidateCount"] == nil, payload["discardedSupplementalCandidateCount"] == nil,
            nodes.allSatisfy({ $0.attributes["visible"] == nil && $0.attributes["candidateVisibilityUnknown"] == nil })
        else { throw invalid() }
        if reason == .applicationOnly {
            guard nodes.count == 1, payload["textResponder"] == nil else { throw invalid() }
        }
        return ["strategy": "full_tree_candidate_visibility_keyboard_batch_v1",
                "visibilityCoverage": "unavailable", "reason": reason.rawValue,
                "candidateCount": NSNull(), "keyboardBatchedCandidateCount": 0, "supplementalNodeCount": 0]
    }

    static func appendSupplements(_ payload: [String: Any], pid: Int, nodes: inout [AXNode]) throws -> [String: Any] {
        guard let strategy = payload["collectionStrategy"] else {
            guard payload["supplementalElements"] == nil, payload["visibilityCoverage"] == nil,
                payload["reason"] == nil, payload["duplicateCandidateCount"] == nil,
                payload["discardedSupplementalCandidateCount"] == nil else { throw invalid() }
            return [:]
        }
        guard strategy as? String == "full_tree_candidate_visibility_keyboard_batch_v1" else { throw invalid() }
        if payload["visibilityCoverage"] as? String == "unavailable" {
            return try structureOnly(payload, nodes: nodes)
        }
        guard let coverage = payload["visibilityCoverage"] as? String,
            let candidates = integer(payload["candidateCount"], maximum: 256),
            let batched = integer(payload["keyboardBatchedCandidateCount"], maximum: candidates),
            let supplements = payload["supplementalElements"] as? [[String: Any]],
            supplements.count <= candidates, nodes.count + supplements.count <= 4096
        else { throw invalid() }
        var collection: [String: Any] = ["strategy": strategy, "visibilityCoverage": coverage,
                                         "candidateCount": candidates, "keyboardBatchedCandidateCount": batched]
        collection["remoteCandidateCount"] = integer(payload["remoteCandidateCount"], maximum: 256 - candidates)
        try appendGroupCounts(payload, to: &collection, maximum: candidates - supplements.count)
        if coverage == "deduplicated_candidates" {
            guard PartialAXReason(payload) == .duplicate, candidates > 0,
                let duplicates = integer(payload["duplicateCandidateCount"], maximum: 256 - candidates),
                duplicates > 0 else { throw invalid() }
            collection["duplicateCandidateCount"] = duplicates
            collection["reason"] = PartialAXReason.duplicate.rawValue
        } else {
            guard coverage == "semantic_candidates", payload["reason"] == nil,
                payload["duplicateCandidateCount"] == nil else { throw invalid() }
        }
        try appendNodes(supplements, pid: pid, nodes: &nodes)
        let window = try keyboardWindowCounts(payload, candidates: candidates, supplements: supplements.count)
        let unknown = try unknownCandidateCount(nodes, expected: candidates - window.omitted)
        if payload["visibilityDemand"] != nil || payload["deferredVisibilityCount"] != nil {
            guard let demand = payload["visibilityDemand"] as? String, ["reading", "editor"].contains(demand),
                  let count = integer(payload["deferredVisibilityCount"], maximum: unknown), count > 0,
                  coverage == "semantic_candidates", supplements.isEmpty else { throw invalid() }
            collection["visibilityDemand"] = demand
            collection["deferredVisibilityCount"] = count
        }
        collection["unknownVisibilityCandidateCount"] = unknown
        collection["omittedSupplementalCandidateCount"] = window.omitted
        collection["discardedSupplementalCandidateCount"] = window.discarded > 0 ? window.discarded : nil
        collection["keyboardWindowMatchedCount"] = window.matched
        collection["keyboardWindowProbed"] = window.probed
        collection["supplementalNodeCount"] = supplements.count
        return collection
    }

    private static func appendGroupCounts(_ payload: [String: Any], to collection: inout [String: Any],
                                          maximum: Int) throws {
        guard payload["visibilityGroupReads"] != nil || payload["groupedCandidateCount"] != nil else { return }
        guard collection["visibilityCoverage"] as? String == "semantic_candidates",
              collection["keyboardBatchedCandidateCount"] as? Int == 0,
              let groups = integer(payload["visibilityGroupReads"], maximum: min(6, maximum / 4)), groups > 0,
              let grouped = integer(payload["groupedCandidateCount"], maximum: maximum) else { throw invalid() }
        collection["visibilityGroupReads"] = groups
        collection["groupedCandidateCount"] = grouped
    }

    private static func appendNodes(_ supplements: [[String: Any]], pid: Int, nodes: inout [AXNode]) throws {
        var identities = Set(nodes.compactMap { node -> String? in
            guard let element = node.attributes["nativeElement"] as? [String: Any] else { return nil }
            return identity(element)
        })
        for record in supplements {
            guard let element = record["element"] as? [String: Any], element["pid"] as? Int == pid,
                element["application"] as? Bool == false, let identifier = identity(element),
                identities.insert(identifier).inserted,
                let native = record["attributes"] as? [String: Any],
                let childCount = integer(record["reportedChildCount"], maximum: Int.max),
                record["parent"] is NSNull, record["hierarchyKnown"] as? Bool == false,
                record["childrenTraversed"] as? Bool == false, record["children"] == nil
            else { throw invalid() }
            var fields = try attributes(native)
            guard fields["visible"] is Bool || fields["candidateVisibilityUnknown"] as? Bool == true
            else { throw invalid() }
            fields.merge([
                "index": nodes.count, "parent": NSNull(), "nativeElement": element,
                "reportedChildCount": childCount, "hierarchyKnown": false, "childrenTraversed": false,
                "attributeSource": "axp-semantic-supplement", "externalProcessReference": false
            ]) { _, new in new }
            nodes.append(AXNode(index: nodes.count, parent: nil, role: role(native), attributes: fields))
        }
    }

    private struct WindowCounts {
        var probed = false
        var matched = 0
        var omitted = 0
        var discarded = 0
    }

    private static func keyboardWindowCounts(_ payload: [String: Any], candidates: Int, supplements: Int) throws
        -> WindowCounts {
        if payload["keyboardWindowProbed"] == nil, payload["keyboardWindowMatchedCount"] == nil,
           payload["omittedSupplementalCandidateCount"] == nil,
           payload["discardedSupplementalCandidateCount"] == nil { return WindowCounts() }
        guard let flag = payload["keyboardWindowProbed"] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(),
              let matched = integer(payload["keyboardWindowMatchedCount"], maximum: supplements),
              let omitted = integer(payload["omittedSupplementalCandidateCount"], maximum: candidates - supplements),
              let discarded = integer(payload["discardedSupplementalCandidateCount"] ?? 0, maximum: omitted),
              flag.boolValue || (matched == 0 && omitted == discarded)
        else { throw invalid() }
        return WindowCounts(probed: flag.boolValue, matched: matched, omitted: omitted, discarded: discarded)
    }

    private static func unknownCandidateCount(_ nodes: [AXNode], expected: Int) throws -> Int {
        var known = Set<String>()
        var unknown = Set<String>()
        for node in nodes {
            guard let element = node.attributes["nativeElement"] as? [String: Any],
                let identifier = identity(element) else { throw invalid() }
            if node.attributes["visible"] is Bool {
                known.insert(identifier)
            } else if node.attributes["candidateVisibilityUnknown"] as? Bool == true {
                unknown.insert(identifier)
            }
        }
        guard known.isDisjoint(with: unknown), known.count + unknown.count == expected else { throw invalid() }
        return unknown.count
    }

    private static func identity(_ element: [String: Any]) -> String? {
        guard let pid = element["pid"] as? Int, pid > 0,
            let identifier = element["objectID"] as? String, UInt64(identifier) != nil else { return nil }
        return "\(pid)/\(identifier)"
    }

    static func integer(_ value: Any?, maximum: Int) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            let integer = Int(number.stringValue), integer >= 0, integer <= maximum else { return nil }
        return integer
    }
}

import XCTest
@testable import IPhoneUseCore

extension AXPObservationTests {
    func testGroupedNavigationMetricsAccountOnlyForExistingCandidates() throws {
        var root = record(1, children: (2...6).map { record($0, label: "Row \($0)") })
        var attributes = try XCTUnwrap(root["attributes"] as? [String: Any])
        attributes.removeValue(forKey: "2025")
        root["attributes"] = attributes
        var value = payload(tree: root)
        value["collectionStrategy"] = "full_tree_candidate_visibility_keyboard_batch_v1"
        value["visibilityCoverage"] = "semantic_candidates"
        value["candidateCount"] = 5
        value["keyboardBatchedCandidateCount"] = 0
        value["supplementalElements"] = [[String: Any]]()
        value["visibilityGroupReads"] = 1
        value["groupedCandidateCount"] = 4
        let snapshot = try AXPSnapshot.decode(value, device: "device")
        XCTAssertEqual(snapshot.collection["visibilityGroupReads"] as? Int, 1)
        XCTAssertEqual(snapshot.collection["groupedCandidateCount"] as? Int, 4)
        XCTAssertFalse(snapshot.hasPartialCandidates)
        for (key, count) in [("visibilityGroupReads", 2), ("groupedCandidateCount", 6),
                             ("keyboardBatchedCandidateCount", 1)] {
            var conflict = value
            conflict[key] = count
            XCTAssertThrowsError(try AXPSnapshot.decode(conflict, device: "device"))
        }
        value["groupedCandidateCount"] = nil
        XCTAssertThrowsError(try AXPSnapshot.decode(value, device: "device"))
    }
}

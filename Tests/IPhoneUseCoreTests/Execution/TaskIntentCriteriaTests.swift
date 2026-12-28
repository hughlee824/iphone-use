import XCTest
import IPhoneUseRunnerSupport
@testable import IPhoneUseCore

final class TaskIntentCriteriaTests: XCTestCase {
    private func intent(_ overrides: TaskReply = [:]) throws -> TaskRoute {
        let request: TaskReply = [
            "queries": ["moss"], "inspectFirst": false, "scopeTitle": "North",
            "scopeType": "project", "searchLabel": "Search this project", "idle": true
        ]
        let raw = try jsonData(request.merging(overrides) { _, new in new })
        let body = try XCTUnwrap(String(data: raw, encoding: .utf8))
        return try TaskRoute.decode(body, goal: "Search for moss in project North only", bounds: nil)
    }

    func testPlannerFieldsNarrowTheIntentWithoutExtendingCallerSurface() throws {
        let route = try intent()
        XCTAssertEqual(route.criteria.searchScopes, ["project"])
        XCTAssertEqual(try route.compile().map(\.kind), [.query])
        for fields: TaskReply in [["scopeTitle": "South"], ["idle": 1], ["searchLabel": "Delete"],
                                  ["resultKind": 3], ["resultKind": "arbitrary"], ["target": "salmon"],
                                  ["cues": Array(repeating: "moss", count: 9)], ["queries": ["new"]]] {
            XCTAssertThrowsError(try intent(fields))
        }
        XCTAssertThrowsError(try TaskRoute(["scopeType": "project"]))
        XCTAssertThrowsError(try TaskController(entry: .delegated, fields: ["goal": "read", "cues": ["word"]]))
        XCTAssertNil(try intent(["fields": ["Price"], "disclosure": "Get"]).criteria.disclosure)
    }

    func testOpeningPlanWarmsThePlannerOnlyWhenAnImageIsNeeded() throws {
        let current = try TaskController(entry: .delegated, fields: ["goal": "Look around"])
        XCTAssertTrue(current.needsOpeningImage)
        let explicit = try TaskController(entry: .delegated, fields: ["goal": "Read", "app": "test.catalog"])
        XCTAssertTrue(explicit.needsOpeningImage)
        var options: TaskReply = ["fromHome": true]
        explicit.start = try TaskStart(removing: &options)
        XCTAssertFalse(explicit.needsOpeningImage)
        explicit.gate = ["North"]
        XCTAssertTrue(explicit.needsOpeningImage)
    }

    func testOnlyUniqueScopedEntryAndSeparateTitleControlCanRunLocally() throws {
        let host = try TaskHarness()
        var title = TaskHarness.row("North", 58, role: "button")
        title.identity = "bar"
        var search = TaskHarness.row("Search project", 310, role: "button", ref: "e2")
        search.identity = "entry"
        var other = TaskHarness.row("Find in this project", 380, role: "button", ref: "e3")
        other.identity = "second"
        let generic = TaskHarness.row("Search", 445, role: "button", ref: "e4")
        let checks = try intent().criteria
        let page = TaskPage(host.frame(1, [title]), result: [:])
        XCTAssertEqual(page.scopeMenu(checks)?.source, "scope_menu")
        let menu = TaskPage(host.frame(2, [title, search, generic]), result: [:])
        XCTAssertNil(menu.scopeMenu(checks))
        XCTAssertEqual(try menu.scopedEntry(checks)?.point, search.center)
        let chain = try intent(["route": ["North", "Search project"]]).compile()
        XCTAssertEqual(page.scopedSteps(chain, criteria: checks).map(\.kind), [.query])
        XCTAssertEqual(menu.scopedSteps(chain, criteria: checks).map(\.kind), [.query])
        let different = try intent(["route": ["North", "Search all"]]).compile()
        XCTAssertEqual(page.scopedSteps(different, criteria: checks).count, 3)
        let conflict = TaskPage(host.frame(3, [title, search, other]), result: [:])
        XCTAssertEqual(conflict.scopedSteps(chain, criteria: checks).count, 3)
        XCTAssertThrowsError(try conflict.scopedEntry(checks))
        var ambiguous = title
        ambiguous.identity = "twin"
        let duplicate = TaskPage(host.frame(4, [title, ambiguous, search]), result: [:])
        XCTAssertNil(try duplicate.scopedEntry(checks))
        XCTAssertNil(try TaskPage(host.frame(5, [search]), result: [:]).scopedEntry(checks))
        let unknown = TaskPage(host.frame(6, [title, generic]), result: [:])
        XCTAssertNil(try unknown.scopedEntry(checks))
    }

    func testNamedMenuCanAbbreviateItsSoleScopedActionWithoutBroadeningToGlobalSearch() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Read North"])
        let header = TaskHarness.row("North", 60, role: "heading")
        let wrapper = TaskHarness.row("Search", 220, role: "unknown", ref: "e2")
        var intent = TaskCriteria()
        intent.scopeTitle = "North"
        intent.scopeType = "project workspace"
        for name in ["Search", "Search project", "Search workspace", "Search company", "Search all"] {
            let entry = TaskHarness.row(name, 220, role: "button", ref: "e3")
            var current = host.frame(1, [header, wrapper, entry])
            current.partial = true
            let page = TaskPage(current, result: [:], controller: control)
            let accepted = ["Search", "Search project", "Search workspace"].contains(name)
            XCTAssertEqual(try page.scopedEntry(intent)?.point, accepted ? entry.center : nil, name)
        }
    }

    func testAPlannedGenericSearchResolvesInTheCurrentNamedObjectOnly() throws {
        let host = try TaskHarness()
        let control = try TaskController(entry: .delegated, fields: ["goal": "Find moss in North"])
        let title = TaskHarness.row("North", 59, role: "button")
        let generic = TaskHarness.row("Search", 293, role: "button", ref: "e2")
        let menu = TaskPage(host.frame(1, [title, generic]), result: [:], controller: control)
        let other = TaskPage(host.frame(2, [generic]), result: [:], controller: control)
        var checks = try intent().criteria
        checks.searchLabel = nil
        checks.scopeType = nil
        for prefix in [["North", "Search"], ["Search"]] {
            let chain = try intent(["route": prefix]).compile()
            XCTAssertEqual(menu.scopedSteps(chain, criteria: checks).map(\.kind), [.query])
            XCTAssertEqual(other.scopedSteps(chain, criteria: checks).count, chain.count)
        }
    }

    func testOneHeadingAndOneScopeMayBeExposedWithSeveralLabels() throws {
        let host = try TaskHarness()
        var title = TaskHarness.row("North", 58, role: "button")
        title.identity = "bar"
        var caption = TaskHarness.row("North", 58, role: "text", ref: "e2")
        caption.identity = "label"
        let unbound = TaskHarness.row("Search project", 310, role: "button", ref: "e3")
        var search = TaskHarness.row("Search project", 310, role: "button", ref: "e4")
        search.identity = "entry"
        var alias = TaskHarness.row("Find in this project", 310, role: "link", ref: "e5")
        alias.identity = "wrapper"
        let checks = try intent().criteria
        let heading = TaskPage(host.frame(1, [caption, title]), result: [:])
        XCTAssertEqual(heading.scopeMenu(checks)?.point, title.center)
        let menu = TaskPage(host.frame(2, [caption, title, unbound, search, alias]), result: [:])
        XCTAssertEqual(try menu.scopedEntry(checks)?.point, search.center)
        let other = TaskHarness.row("Delete", 310, role: "button", ref: "e6")
        let blocked = TaskPage(host.frame(3, [title, search, alias, other]), result: [:])
        XCTAssertThrowsError(try blocked.scopedEntry(checks))
    }

    func testScopedSearchAfterRefusalStartsFromTheActualMenu() throws {
        for visible in [true, false] {
            let host = try TaskHarness(), planner = TaskPlannerStub()
            let control = try TaskController(entry: .delegated, fields: ["goal": "Find moss in North"])
            let route = try intent(["live": true])
            control.routeReady = PreparedRoute(stop: {}, prepare: { route })
            var name = TaskHarness.row("North", 63, role: "button")
            name.identity = "bar"
            var action = TaskHarness.row("Search project", 350, role: "button", ref: "e2")
            action.identity = "entry"
            let search = TaskHarness.row("Search", 72, role: "search_field", value: "", focused: true)
            let result = TaskHarness.row("Search", 72, role: "search_field", value: "moss", focused: true)
            let facts: TaskReply = ["sourceObservationID": "o1", "rejectedObservationID": "o2",
                                    "sessionClosing": false, "controlAvailable": true]
            let refused: TaskReply = ["ok": false, "outcome": "not_dispatched", "result": facts,
                                      "error": ["code": "target_region_changed"]]
            let current = visible ? [name, action] : [name]
            host.replies = try [host.reply(host.frame(1, [name])), refused, host.reply(host.frame(2, current))]
            if !visible { host.replies.append(try host.reply(host.frame(3, [name, action], body: 64), source: "o2")) }
            host.replies.append(try host.reply(host.frame(4, [search]), source: visible ? "o2" : "o3"))
            host.replies.append(try host.reply(host.frame(5, [result]), source: "o4"))
            planner.decisions = [TaskDecision(steps: [], note: "Reviewed", outcome: .answer, sources: ["o5"])]
            let output = try host.continuous(control, planner: planner)
            XCTAssertEqual(output["ok"] as? Bool, true)
            XCTAssertEqual(host.calls.filter { $0 == "tap" }.count, visible ? 2 : 3)
            XCTAssertEqual(host.calls.last, "type")
            XCTAssertNil(planner.contexts.first?["obstacle"])
        }
    }

    func testOriginalSectionOwnsItsFieldsAcrossPages() throws {
        let host = try TaskHarness()
        let route = try intent(["reading": "document", "terms": ["Overview"], "section": true,
                                "fields": ["Length", "Access"], "disclosure": "Access"])
        let step = try XCTUnwrap(route.compile().last)
        var state = TaskReadingEvidence(step, criteria: route.criteria)
        let image = TaskVision(lines: [], body: Data(), header: Data(), height: host.screen.height)
        func scan(_ index: Int, _ rows: [TaskElement]) {
            state.scan(TaskPage(host.frame(index, rows), result: [:]), image: image, identities: [], delegated: true)
        }
        scan(1, [TaskHarness.row("Access", 205), TaskHarness.row("Overview", 688)])
        XCTAssertNil(state.reason)
        scan(2, [TaskHarness.row("Min length", 151), TaskHarness.row("Access, members", 370)])
        XCTAssertEqual(state.reason, "disclosure")
        XCTAssertEqual(state.summary["unseen"] as? [String], ["Length"])
        XCTAssertEqual(state.summary["observed"] as? [String: String], ["Access": "o2"])
        let other = try TaskStep(["op": "read", "section": true, "terms": ["Map"]], continuous: true)
        XCTAssertFalse(route.criteria.applies(to: other))
        XCTAssertTrue(TaskReadingEvidence(other, criteria: route.criteria).criteria.fields.isEmpty)
    }

    func testOnlyStandaloneRowMetadataDistinguishesDocuments() {
        func type(_ label: String) -> TaskPage.DocumentType {
            TaskPage.documentType(TaskHarness.row(label, 270))
        }
        XCTAssertEqual(type("How to make a video"), .unknown)
        XCTAssertEqual(type("How to make a video\nArticle"), .document)
        XCTAssertEqual(type("Pine • Video"), .skip)
        XCTAssertEqual(type("Pine, photo post, Ad"), .skip)
        XCTAssertEqual(type("An article, title only"), .unknown)
    }

    func testDownArrowNeedsBothArmsAndCorrectDirection() {
        func chevron(upward: Bool) -> Data {
            var pixels = Data(repeating: 240, count: 24 * 16 * 3)
            for column in 2...21 {
                let row = 12 - abs(12 - column)
                let index = ((upward ? 15 - row : row) * 24 + column) * 3
                for offset in 0..<3 { pixels[index + offset] = 10 }
            }
            return pixels
        }
        XCTAssertTrue(TaskDisclosure.downward(chevron(upward: false)))
        XCTAssertFalse(TaskDisclosure.downward(chevron(upward: true)))
        XCTAssertFalse(TaskDisclosure.downward(Data(repeating: 120, count: 24 * 16 * 3)))
    }
}

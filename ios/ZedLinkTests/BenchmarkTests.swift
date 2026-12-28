import XCTest
@testable import ZedLink

final class BenchmarkTests: XCTestCase {
    private func makeRun(_ kind: BenchmarkKind) -> BenchmarkRun {
        let plan = BenchmarkPlan(scope: ["fixture"], kind: kind, skill: "math", model: "Test",
                                 harness: "Fixture", configuration: nil, title: "Fixture")
        return BenchmarkRun(plan: plan, start: 1, firstEntry: 7, previousChildren: ["old"])
    }

    private func snapshot(_ test: BenchmarkRun, tool: String? = nil, children: [String] = [],
                          extraUser: Bool = false, busy: Bool = false) -> ThreadSnapshot {
        var entries = ["## User\n\n" + test.plan.prompt]
        if let tool { entries.append("**Tool Call: \(tool)**\nStatus: Completed") }
        if extraUser { entries.append("## User\n\nAnother prompt") }
        entries.append("## Assistant\n\n102,104")
        let agents = children.map { NativeSubagent(id: $0, title: $0, status: "completed", currentTurnID: nil, entries: []) }
        return ThreadSnapshot(threadID: "t", title: "Test", status: busy ? "Generating" : "Idle",
                              currentTurnID: busy ? 123 : nil, instanceID: "i", epoch: "e", lastSequence: 20,
                              entries: entries, entryStartIndex: 7, totalEntries: 7 + entries.count, hasOlderEntries: true,
                              activityEntries: [], truncated: false, activityTruncated: false, pendingApprovals: [],
                              rewindPoints: [], subagents: agents)
    }

    func testMeasuresOnlyTheConfirmedTurn() {
        var item = makeRun(.model)
        var page = snapshot(item)
        item.observe(page, now: 1.5)
        XCTAssertNil(item.duration)
        item.accepted = true
        item.observe(snapshot(makeRun(.model)), now: 1.9)
        XCTAssertNil(item.firstReply)
        page = snapshot(item, busy: true)
        item.observe(page, now: 2)
        XCTAssertNil(item.duration)
        XCTAssertEqual(item.firstReply, 1)
        page = snapshot(item)
        item.observe(page, now: 5)
        XCTAssertEqual(item.duration, 4)
        XCTAssertTrue(item.passed)
    }

    func testRequiresSetupEvidence() {
        for kind in [BenchmarkKind.skill, .team, .harness] {
            var item = makeRun(kind)
            item.accepted = true
            let page = snapshot(item, children: ["old", "first"])
            item.observe(page, now: 3)
            XCTAssertFalse(item.passed)
        }
        for (kind, tool) in [(BenchmarkKind.harness, "list_directory"), (.skill, "Skill math")] {
            var item = makeRun(kind)
            item.accepted = true
            let page = snapshot(item, tool: tool)
            item.observe(page, now: 4)
            XCTAssertTrue(item.passed)
        }
        var team = makeRun(.team)
        team.accepted = true
        let page = snapshot(team, children: ["old", "first", "second"])
        team.observe(page, now: 6)
        XCTAssertEqual(team.children, 2)
        XCTAssertTrue(team.passed)
        XCTAssertFalse(BenchmarkKind.validSkill("math\nrun something"))
        XCTAssertFalse(BenchmarkKind.validSkill("../outside"))
    }

    func testRejectsOverlappingPrompts() {
        var item = makeRun(.model)
        item.accepted = true
        let page = snapshot(item, extraUser: true)
        item.observe(page, now: 3)
        XCTAssertFalse(item.passed)
        XCTAssertNil(item.firstReply)
    }

    func testHostIdentityAndProjectLinks() {
        for (os, title) in [("linux", "Linux"), ("windows", "Windows"), ("macos", "macOS")] {
            let row: [String: Any] = ["target_id": "first", "label": "Notes", "available": true,
                                      "instance_id": "1", "epoch": "A", "desktop_os": os, "desktop_name": "Studio"]
            var target = ZedTarget.parse(row)
            XCTAssertEqual(target?.desktopDescription, "Studio · \(title)")
            target?.stale = true
            XCTAssertNil(target?.desktopDescription)
        }
        XCTAssertEqual(RemoteImage.relativeFile("./assets/mock%20up.html"), "assets/mock up.html")
        for path in ["../secret", "%2e%2e/escape", "file:///private", "javascript:alert(1)", "//host/path"] {
            XCTAssertNil(RemoteImage.relativeFile(path))
        }
    }

    func testLegacyDeliveryRequiresExactNativeEvidence() {
        let send = PendingSend(id: "a", instanceID: "i", epoch: "e", threadID: "t", text: "Test")
        var result: [String: Any] = ["known": true, "native_request_id": "d:a", "thread_id": "t",
                                      "outcome": "unknown", "entry_index": 7]
        XCTAssertNil(send.confirmedDelivery(result))
        result["desktop_turn_active"] = true
        XCTAssertNotNil(send.confirmedDelivery(result))
        result["desktop_turn_active"] = false
        result["submission_completed"] = true
        XCTAssertNotNil(send.confirmedDelivery(result))
        result["thread_id"] = "different"
        XCTAssertNil(send.confirmedDelivery(result))
    }
}

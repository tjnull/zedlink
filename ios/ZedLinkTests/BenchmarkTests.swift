import XCTest
import CryptoKit
@testable import ZedLink

final class BenchmarkTests: XCTestCase {
    func testBenchmarkModelIdentityAndScope() throws {
        let models = [
            ["provider_id": "lab", "id": "brain", "name": "Brain 256K"],
            ["provider_id": "other", "id": "brain", "name": "Brain 256K"]
        ]
        func plan(_ provider: String, thread: String = "native") -> BenchmarkPlan {
            let settings = NativeThreadSettings.parse([
                "configuration_owner": "zed", "models": models,
                "model": ["provider_id": provider, "id": "brain"]
            ])
            return BenchmarkPlan(scope: [thread], kind: .model, skill: "",
                                 model: settings.modelName ?? "", harness: "Zed Agent",
                                 configuration: settings, title: "Synthetic workspace")
        }
        let reviewed = plan("lab")
        XCTAssertEqual(reviewed.setup, "Brain 256K · lab · Zed Agent")
        let selector = try XCTUnwrap(reviewed.configuration?.benchmarkSelector)
        XCTAssertEqual(selector.choices.filter { $0.matches("LAB") }.map(\.id), ["lab\nbrain"])
        XCTAssertEqual(selector.choices.filter { $0.matches("256k") }.count, 2)
        XCTAssertTrue(plan("lab").matchesReviewedSetup(reviewed))
        XCTAssertFalse(plan("other").matchesReviewedSetup(reviewed))
        XCTAssertFalse(plan("lab", thread: "different").matchesReviewedSetup(reviewed))
        XCTAssertNil(plan("removed").configuration?.benchmarkProvider)
        let external = NativeThreadSettings.parse(["configuration_owner": "external_agent", "models": models])
        XCTAssertNil(external.benchmarkSelector)
        XCTAssertNil(external.benchmarkProvider)
    }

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

    func testCustomCaseChecksAnswerLocallyAndExportsOnlyMetrics() throws {
        var plan = makeRun(.custom).plan
        XCTAssertFalse(plan.valid)
        plan.caseName = "arithmetic"
        plan.customTask = "private case question"
        plan.expected = "102,104"
        XCTAssertTrue(plan.valid)
        XCTAssertFalse(plan.prompt.contains(plan.expected))
        var run = BenchmarkRun(plan: plan, start: 1, firstEntry: 7, previousChildren: [])
        run.accepted = true
        let reply = snapshot(run)
        run.observe(reply, now: 3)
        XCTAssertTrue(run.passed)
        let sample = try XCTUnwrap(BenchmarkSample(run))
        for text in [try XCTUnwrap(BenchmarkSample.export([sample])), BenchmarkSample.csv([sample])] {
            XCTAssertFalse(text.contains(plan.customTask))
            XCTAssertFalse(text.contains(plan.expected))
            XCTAssertTrue(text.contains(plan.caseName))
        }
        XCTAssertEqual(BenchmarkSample.percentile([1, 8, 2], 50), 2)
        XCTAssertEqual(BenchmarkSample.percentile([1, 8, 2], 95), 8)
        XCTAssertNil(BenchmarkSample.percentile([], 95))
        let suite = "benchmark-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let archive = BenchmarkArchive(name: "workspace", defaults: defaults, vault: LocalVault(testKey: SymmetricKey(size: .bits256)))
        try archive.remember(sample)
        XCTAssertTrue(try archive.read().isEmpty)
        archive.setEnabled(true)
        try archive.remember(sample)
        try archive.remember(sample)
        XCTAssertEqual(try archive.read(), [sample])
        archive.setEnabled(false)
        XCTAssertTrue(try archive.read().isEmpty)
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

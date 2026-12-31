import XCTest
import Security
import UIKit
@testable import ZedLink

final class CompanionTests: XCTestCase {
    @MainActor func testSeparateTurnPhasesAndRetiredTurns() {
        var first: [String: Any] = ["status": "Generating", "current_turn_id": 5, "approval_count": 1]
        let second: [String: Any] = ["status": "Generating", "current_turn_id": 8, "input_count": 1]
        XCTAssertEqual(LockScreenProgress.progress(first, turn: 5).phase, "approval")
        XCTAssertEqual(LockScreenProgress.progress(second, turn: 8).phase, "input")
        XCTAssertTrue(LockScreenProgress.progress(first, turn: 4).ended)
        first["status"] = "Idle"
        first["current_turn_id"] = nil
        XCTAssertEqual(LockScreenProgress.progress(first, turn: 5).phase, "finished")
        XCTAssertFalse(LockScreenProgress.progress(second, turn: 8).ended)
        XCTAssertTrue(LockScreenProgress.progress([:], turn: 8).ended)
    }

    func testWatchSummaryIsMinimalAndExpires() throws {
        let now = Date(timeIntervalSince1970: 5000)
        let report = WatchReport(sampled: now, connected: true, running: 2, attention: 1,
            agents: [.init(id: 1, phase: "Working", updated: now)])
        let data = try JSONEncoder().encode(report)
        let decoded = try JSONDecoder().decode(WatchReport.self, from: data)
        XCTAssertEqual(decoded, report)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(payload.keys), ["sampled", "connected", "running", "attention", "agents"])
        let agent = try XCTUnwrap((payload["agents"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(agent.keys), ["id", "phase", "updated"])
        XCTAssertTrue(decoded.isCurrent(at: now))
        XCTAssertFalse(decoded.isCurrent(at: now.addingTimeInterval(90)))
        XCTAssertFalse(WatchReport.unavailable.isCurrent(at: now))
    }

    func testSharedItemsRoundTripAndRetention() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let sender = try ShareInbox(root: root)
        let receiver = try ShareInbox(root: root)
        let item = SharedDraft(text: "https://example.invalid/demo")
        try sender.save(item)
        XCTAssertEqual(try receiver.items(), [item])
        try receiver.remove(item.id)
        XCTAssertTrue(try sender.items().isEmpty)
        XCTAssertThrowsError(try sender.save(SharedDraft(text: " ")))
        XCTAssertThrowsError(try sender.save(SharedDraft(text: String(repeating: "🟢", count: 751))))
        XCTAssertThrowsError(try sender.save(SharedDraft(jpeg: Data(count: 4))))
        XCTAssertThrowsError(try sender.save(SharedDraft(text: "bad\u{0000}text")))
        for index in 1...12 { try sender.save(SharedDraft(text: "Item \(index)")) }
        XCTAssertThrowsError(try sender.save(item))
        XCTAssertTrue(try receiver.items(now: Date().addingTimeInterval(86_401)).isEmpty)
    }

    func testImageInboxKeepsReviewableJPEG() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).image { context in
            context.cgContext.setFillColor(UIColor.blue.cgColor)
            context.cgContext.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        }
        let bytes = try XCTUnwrap(image.jpegData(compressionQuality: 0.8))
        let sender = try ShareInbox(root: root)
        let receiver = try ShareInbox(root: root)
        try sender.save(SharedDraft(jpeg: bytes))
        let item = try XCTUnwrap(try receiver.items().first)
        XCTAssertEqual(item.jpeg, bytes)
        XCTAssertNotNil(UIImage(data: try XCTUnwrap(item.jpeg)))
        XCTAssertThrowsError(try sender.save(SharedDraft(jpeg: bytes + Data(count: 1_048_576))))
        try receiver.remove(item.id)
        XCTAssertTrue(try sender.items().isEmpty)
    }

    func testHardwareParsingDeduplicationAndExport() throws {
        var stats = BenchmarkHardware()
        var values: [String: Any] = ["timestamp": 10, "logical_cpus": 6, "memory_total_mib": 1000,
            "memory_used_mib": 410, "swap_used_mib": 10, "swap_total_mib": 100]
        func parse() -> HardwareSample? { HardwareSample.parse(["enabled": true, "sample": values]) }
        XCTAssertNil(HardwareSample.parse(["enabled": false, "sample": values]))
        stats.ingest(try XCTUnwrap(parse()))
        XCTAssertNil(stats.meanCPU)
        XCTAssertNil(stats.peakGPU)
        values["timestamp"] = 12
        values["cpu_percent"] = 60
        values["gpus"] = [["index": 1, "busy_percent": 84, "vram_total_mib": 500, "vram_used_mib": 450]]
        stats.ingest(try XCTUnwrap(parse()))
        stats.ingest(try XCTUnwrap(parse()))
        values["timestamp"] = 14
        values["cpu_percent"] = 20
        values["memory_used_mib"] = 800
        stats.ingest(try XCTUnwrap(parse()))
        XCTAssertEqual(stats.samples, 3)
        XCTAssertEqual(stats.meanCPU, 40)
        XCTAssertEqual(stats.peakCPU, 60)
        XCTAssertEqual(stats.peakRAMMiB, 800)
        XCTAssertEqual(stats.peakVRAMMiB, 450)
        XCTAssertEqual(stats.peakGPU, 84)
        XCTAssertEqual(stats.csv.count, 8)
        values["cpu_percent"] = 101
        XCTAssertNil(parse())
        let plan = BenchmarkPlan(scope: ["private"], kind: .model, skill: "", model: "demo",
                                 harness: "fixture", configuration: nil, title: "hidden")
        var run = BenchmarkRun(plan: plan, start: 2, firstEntry: 0, previousChildren: [])
        run.hardware = stats
        run.finish("Test", now: 6)
        let sample = try XCTUnwrap(BenchmarkSample(run))
        let csv = BenchmarkSample.csv([sample])
        XCTAssertTrue(csv.contains("ram_peak_mib"))
        XCTAssertTrue(csv.contains(",800,10,84,450"))
        XCTAssertTrue(try XCTUnwrap(BenchmarkSample.export([sample])).contains("peakVRAMMiB"))
    }
}

extension CompanionTests {
    func testHomeCatalogAndTerminalBounds() throws {
        XCTAssertEqual(HomeTerminal.tail("one\ntwo\nthree\nfour\n"), "two\nthree\nfour")
        XCTAssertEqual(HomeTerminal.tail(String(repeating: "a", count: 300)).count, 120)
        let page = try XCTUnwrap(PublishedPage(["url": "http://localhost:3000/app", "interactive": true]))
        XCTAssertTrue(page.interactive)
        for url in ["http://localhost:3000/?key=value", "http://localhost:1234/#token",
                    "https://example.invalid", "http://localhost.example.invalid"] {
            XCTAssertNil(PublishedPage(["url": url]))
        }
    }

    func testSimulatorGestureUsesDisplayedFrameAndBounds() throws {
        let size = CGSize(width: 180, height: 360)
        let center = CGPoint(x: 90, y: 180)
        let tap = try XCTUnwrap(SimulatorGesture.request(from: center, to: center, size: size, frame: "a"))
        XCTAssertEqual(tap["action"] as? String, "tap")
        XCTAssertEqual(tap["frame"] as? String, "a")
        XCTAssertEqual(tap["x"] as? Double, 0.5)
        XCTAssertNil(tap["end_x"])
        let swipe = try XCTUnwrap(SimulatorGesture.request(from: center, to: .zero, size: size, frame: "b"))
        XCTAssertEqual(swipe["action"] as? String, "swipe")
        XCTAssertEqual(swipe["end_y"] as? Double, 0)
        XCTAssertNil(SimulatorGesture.request(from: center, to: CGPoint(x: -1, y: 0), size: size, frame: "a"))
        XCTAssertNil(SimulatorGesture.request(from: center, to: center, size: size, frame: ""))
        XCTAssertNil(SimulatorGesture.request(from: .zero, to: .zero, size: .zero, frame: "a"))
    }

    @MainActor func testPlanSeparatesMachinesAndBoundsDrafts() {
        let plan = AgentPlan()
        let thread = NativeThread(id: "same", title: "Shared", status: "Idle", currentTurnID: nil)
        let target = ZedTarget(id: "same", label: "Project", available: true, instanceID: "i", epoch: "e")
        for index in 0..<9 {
            let profile = ConnectionProfile(name: "Machine", route: .local, endpoint: "https://test.invalid", gatewayID: String(index))
            plan.toggle(MachineSession(profile: profile, target: target, thread: thread))
        }
        XCTAssertEqual(plan.destinations.count, 8)
        if let first = plan.destinations.first { plan.toggle(first) }
        XCTAssertEqual(plan.destinations.count, 7)
        XCTAssertFalse(AgentPlan.canDraft("  /run"))
        XCTAssertFalse(AgentPlan.canDraft("  "))
        XCTAssertFalse(AgentPlan.canDraft(String(repeating: "a", count: 3001)))
        XCTAssertTrue(AgentPlan.canDraft("Review the migration"))
        plan.clear()
        XCTAssertTrue(plan.destinations.isEmpty)
    }

    func testWidgetKeychainScopeIsExplicitAndSeparate() throws {
        let group = "ABCDE12345." + AgentSummary.kind
        let request = try XCTUnwrap(AgentSummary.query(group: group))
        XCTAssertEqual(request[kSecAttrAccessGroup as String] as? String, group)
        XCTAssertEqual(request[kSecAttrService as String] as? String, AgentSummary.kind)
        XCTAssertNil(AgentSummary.query(group: nil))
        XCTAssertNil(AgentSummary.query(group: "." + AgentSummary.kind))
        XCTAssertNil(AgentSummary.query(group: "ABCDE12345.dev.zedlink.app"))
    }

    func testAnonymousWidgetExpiryAndProviderFreshness() throws {
        let now = Date(timeIntervalSince1970: 2000)
        let summary = AgentSummary(sampled: now, running: 3, attention: 1)
        let data = try JSONEncoder().encode(summary)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["sampled", "running", "attention"])
        XCTAssertEqual(AgentSummary.decode(data, now: now), summary)
        XCTAssertNil(AgentSummary.decode(data, now: now.addingTimeInterval(90)))
        XCTAssertNil(AgentSummary.decode(Data(), now: now))
        let invalid = AgentSummary(sampled: now, running: -1, attention: 1)
        XCTAssertNil(AgentSummary.decode(try JSONEncoder().encode(invalid), now: now))
        XCTAssertTrue(summary.current(at: now))
        XCTAssertFalse(summary.current(at: now.addingTimeInterval(-1)))
        XCTAssertFalse(summary.current(at: now.addingTimeInterval(90)))
        let limit = ProviderLimit(provider: "local", unit: "tokens", limit: 3000, remaining: 2000, observed: 2000, reset: 3000)
        XCTAssertTrue(limit.matches("local", at: 2300))
        XCTAssertFalse(limit.matches("local", at: 2301))
        XCTAssertFalse(limit.matches("other", at: 2000))
        XCTAssertFalse(limit.matches("local", at: 1999))
    }

    @MainActor func testDocumentExcerptsAndShortcutDestination() throws {
        let text = String(repeating: "界", count: 1000)
        let excerpt = try XCTUnwrap(SharedDocument.excerpt(text, name: "test.log", partial: false))
        XCTAssertTrue(excerpt.text.hasPrefix("Excerpt from test.log\n"))
        XCTAssertTrue(excerpt.text.hasSuffix(String(repeating: "界", count: 933)))
        XCTAssertTrue(excerpt.valid)
        XCTAssertNil(SharedDocument.excerpt("binary\u{0}data", name: "demo", partial: false))
        let draft = SharedDraft(text: "Check this", destination: "API")
        XCTAssertEqual(try JSONDecoder().decode(SharedDraft.self, from: JSONEncoder().encode(draft)), draft)
        XCTAssertFalse(SharedDraft(text: "Review", destination: "API\nServer").valid)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([0xff, 0xfe]).write(to: url)
        XCTAssertNil(SharedDocument.read(url))
        try Data("log level = info".utf8).write(to: url)
        let log = try XCTUnwrap(SharedDocument.read(url))
        XCTAssertEqual(log.text, "File " + url.lastPathComponent + "\nlog level = info")
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 100))
        try renderer.pdfData { context in
            context.beginPage()
            ("Fixture PDF" as NSString).draw(at: CGPoint(x: 10, y: 10), withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
        }.write(to: url)
        let document = try XCTUnwrap(SharedDocument.read(url))
        XCTAssertTrue(document.text.contains("Fixture PDF"), document.text)
    }
}

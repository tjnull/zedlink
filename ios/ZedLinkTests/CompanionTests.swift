import XCTest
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

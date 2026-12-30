import XCTest
@testable import ZedLink

@MainActor final class NotificationResponseQueueTests: XCTestCase {
    private func fields(created: String? = "1000") -> [String: String] {
        var data = ["gateway": "gateway", "target": "target", "instance": "instance", "epoch": "epoch",
                    "thread": "thread", "turn": "1", "approval": "approval", "child": ""]
        data["created"] = created
        return data
    }
    func testReminderIsBoundToAnEpochAndCannotApprove() throws {
        let suite = "reminder-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = NotificationResponseQueue(defaults: defaults, now: { 1000 })
        var data = ["type":"reminder", "gateway":"g", "target":"t", "instance":"i", "thread":"a"]
        queue.enqueue(id: "incomplete", data: data, action: "approve")
        XCTAssertNil(queue.claim())
        data["epoch"] = "epoch"
        queue.enqueue(id: "complete", data: data, action: "approve")
        XCTAssertEqual(queue.claim()?.action, "review")
        XCTAssertNil(queue.claim())
    }

    func testRelaunchRestoresResponseAndClaimsItOnce() throws {
        let suite = "notification-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = NotificationResponseQueue(defaults: defaults, now: { 1000 })
        queue.enqueue(id: "request", data: fields(), action: "approve")
        queue.enqueue(id: "request", data: fields(), action: "deny")
        let restored = NotificationResponseQueue(defaults: defaults, now: { 1001 })
        XCTAssertEqual(restored.claim()?.action, "approve")
        XCTAssertNil(restored.claim())
        let reopened = NotificationResponseQueue(defaults: defaults, now: { 1002 })
        reopened.enqueue(id: "request", data: fields(), action: "approve")
        XCTAssertNil(reopened.claim())
    }
    func testExpiredFutureAndIncompleteResponsesAreRejected() throws {
        let suite = "notification-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = NotificationResponseQueue(defaults: defaults, now: { 100000 })
        queue.enqueue(id: "expired", data: fields(), action: "approve")
        queue.enqueue(id: "future", data: fields(created: "100001"), action: "approve")
        queue.enqueue(id: "incomplete", data: ["created": "100000"], action: "approve")
        XCTAssertNil(queue.claim())
    }
    func testLegacyAlertsOnlyOpenReviewAndQueueIsBounded() throws {
        let suite = "notification-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = NotificationResponseQueue(defaults: defaults, now: { 1000 })
        for index in 0..<40 { queue.enqueue(id: "request-\(index)", data: fields(created: nil), action: "approve") }
        var count = 0
        while let response = queue.claim() { XCTAssertEqual(response.action, "review"); count += 1 }
        XCTAssertEqual(count, 16)
    }
    func testFailureAlertsAreReviewOnlyAndSurviveRelaunch() throws {
        let suite = "notification-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = NotificationResponseQueue(defaults: defaults, now: { 1000 })
        let data = ["gateway": "gateway", "target": "target", "instance": "instance", "epoch": "epoch",
                    "thread": "thread", "type": "agent_error", "created": "1000"]
        queue.enqueue(id: "failure", data: data, action: "approve")
        let restored = NotificationResponseQueue(defaults: defaults, now: { 1001 })
        let response = try XCTUnwrap(restored.claim())
        XCTAssertEqual(response.action, "review")
        XCTAssertEqual(response.data["thread"], "thread")
        XCTAssertNil(restored.claim())
    }

    func testTurnAndInputAlertsCanOnlyOpenReview() throws {
        let suite = "notification-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = NotificationResponseQueue(defaults: defaults, now: { 1000 })
        for type in ["turn_status", "input_needed", "compaction"] {
            let data = ["gateway": "gateway", "target": "target", "instance": "instance", "epoch": "epoch",
                        "thread": "thread", "type": type, "created": "1000"]
            queue.enqueue(id: type, data: data, action: "approve")
            XCTAssertEqual(queue.claim()?.action, "review")
        }
    }

    func testScopedPushCanOnlyOpenReviewAndCannotReplay() throws {
        let suite = "notification-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = NotificationResponseQueue(defaults: defaults, now: { 1000 })
        let push = ["type": "push", "gateway": "gateway", "target": "other-workspace",
                    "thread": "shared-id", "instance": "instance", "epoch": "epoch", "event": "event", "created": "1000"]
        queue.enqueue(id: "event", data: push, action: "approve")
        let result = try XCTUnwrap(queue.claim())
        XCTAssertEqual(result.data["target"], "other-workspace")
        XCTAssertEqual(result.action, "review")
        queue.enqueue(id: "event", data: push, action: "deny")
        XCTAssertNil(queue.claim())
        queue.enqueue(id: "missing-epoch", data: push.filter { $0.key != "epoch" }, action: "review")
        XCTAssertNil(queue.claim())
    }

    func testBackgroundTapStaysOnItsGatewayAndExpires() throws {
        let suite = "tap-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "zedlink.approvalNotifications")
        let notifications = ApprovalNotifications(defaults: defaults)
        let gateway = UUID().uuidString
        let receipt = UUID()
        let now = Date()
        var tap = ["type": "push", "gateway": gateway, "test_receipt": receipt.uuidString]
        notifications.recordTestTap(tap, now: now)
        XCTAssertNil(notifications.testTap(for: gateway))
        tap["type"] = "push_test"
        notifications.recordTestTap(tap, now: now)
        XCTAssertNil(notifications.testTap(for: UUID().uuidString))
        XCTAssertNil(notifications.testTap(for: gateway, now: now.addingTimeInterval(301)))
        notifications.finishTestTap(UUID())
        XCTAssertEqual(notifications.testTap(for: gateway.lowercased()), receipt)
        notifications.finishTestTap(receipt)
        XCTAssertNil(notifications.testTap(for: gateway))
    }

    func testOlderPushAndDeliveryTestCanOpen() throws {
        let suite = "notification-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = NotificationResponseQueue(defaults: defaults, now: { 1000 })
        queue.enqueue(id: "legacy-route", data: ["type": "push", "gateway": "gateway", "target": "target", "thread": "thread"], action: "review")
        queue.enqueue(id: "test", data: ["type": "push_test", "gateway": "gateway"], action: "review")
        XCTAssertEqual(queue.claim()?.data["type"], "push")
        XCTAssertEqual(queue.claim()?.data["type"], "push_test")
    }

}

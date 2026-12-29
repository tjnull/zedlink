import CryptoKit
import XCTest
@testable import ZedLink

final class MobileReliabilityTests: XCTestCase {
    func testDraftMigrationAndRecordIsolation() throws {
        let suite = "draft-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vault = LocalVault(testKey: SymmetricKey(size: .bits256))
        let fixture = String(repeating: "legacy text", count: 10)
        defaults.set(fixture, forKey: "one")
        XCTAssertEqual(try vault.draft("one", defaults: defaults), fixture)
        let sealed = try XCTUnwrap(defaults.data(forKey: "one"))
        XCTAssertNil(sealed.range(of: Data(fixture.utf8)))
        XCTAssertEqual(try vault.draft("one", defaults: defaults), fixture)
        defaults.set(sealed, forKey: "two")
        XCTAssertThrowsError(try vault.draft("two", defaults: defaults))
        var damaged = sealed
        damaged[0] ^= 0x01
        defaults.set(damaged, forKey: "one")
        XCTAssertThrowsError(try vault.draft("one", defaults: defaults))
        try vault.saveDraft("", name: "one", defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "one"))
    }

    func testOlderPreferencesAndSnoozeBoundaries() throws {
        let legacy = Data(#"{"quiet_start":0,"quiet_end":0,"attention_only":true,"muted":[["a","thread","t"]]}"#.utf8)
        var settings = try JSONDecoder().decode(AlertPreferences.self, from: legacy)
        XCTAssertNil(settings.snooze)
        let now = Date(timeIntervalSince1970: 10_000)
        settings.pause(for: 15, now: now)
        XCTAssertEqual(settings.pausedUntil(at: now), now.addingTimeInterval(900))
        XCTAssertNil(settings.pausedUntil(at: now.addingTimeInterval(900)))
        XCTAssertNil(settings.pausedUntil(at: now.addingTimeInterval(-1)))
        let result = try JSONDecoder().decode(AlertPreferences.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(result, settings)
        XCTAssertEqual(result.muted, [["a", "thread", "t"]])
    }

    func testReceiptsRemainScopedToOneConversation() {
        let one = PendingSend(id: "1", instanceID: "desktop", epoch: "a", threadID: "one", text: nil)
        let two = PendingSend(id: "2", instanceID: "desktop", epoch: "a", threadID: "two", text: nil)
        XCTAssertEqual(DeliveryReceipts.matching([one, two], thread: "two")?.id, "2")
        XCTAssertNil(DeliveryReceipts.matching([one, two], thread: "three"))
        XCTAssertNil(one.confirmedDelivery(["known": true, "thread_id": "two", "native_request_id": "device:1", "outcome": "removed"]))
    }

    @MainActor func testConfirmedFormOutcomesAndMissingRows() {
        let rows = [["elicitation_id": "a", "status": "accepted"],
                    ["elicitation_id": "b", "status": "pending"],
                    ["elicitation_id": "c", "status": "canceled"]]
        let results = SessionManager.resolvedInputs(rows)
        XCTAssertEqual(results["a"], "Answer submitted")
        XCTAssertEqual(results["c"], "Input canceled")
        XCTAssertNil(results["b"])
        XCTAssertNil(results["unknown"])
    }

    @MainActor func testSavedTerminalDraftsAreScopedAndBounded() {
        let session = SessionManager()
        XCTAssertEqual(TerminalSearch.matches("pAss", in: "PASS 1\nFAIL\npass 2"), ["PASS 1", "pass 2"])
        XCTAssertTrue(TerminalSearch.matches("", in: "PASS").isEmpty)
        let scope = session.terminalInputScope
        session.rememberTerminalCommand("other", scope: scope + ["other"])
        session.rememberTerminalCommand("one\ntwo", scope: scope)
        XCTAssertTrue(session.terminalHistory.isEmpty)
        for index in 0...15 { session.rememberTerminalCommand("test \(index)", scope: scope) }
        session.rememberTerminalCommand("test 8", scope: scope)
        XCTAssertEqual(session.terminalHistory[scope]?.first, "test 8")
        XCTAssertEqual(session.terminalHistory[scope]?.count, 12)
        XCTAssertFalse(session.terminalHistory[scope]?.contains("test 1") ?? true)
    }

    func testShortcutRoutesAreNavigationOnly() throws {
        XCTAssertEqual(WorkspaceDestination(route: try XCTUnwrap(URL(string: "zedlink://activity"))), .activity)
        for route in ["zedlink://activity?approve=true", "zedlink://connections/other", "zedlink://terminal", "https://sessions"] {
            XCTAssertNil(WorkspaceDestination(route: try XCTUnwrap(URL(string: route))))
        }
    }
}

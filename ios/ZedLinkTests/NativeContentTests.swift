import XCTest
import UIKit
import SwiftUI
@testable import ZedLink

final class ComposerFollowUpTests: XCTestCase {
    func testDesktopProjectsRequireControlAndValidHandles() {
        let id = UUID().uuidString
        let projects = [["id": id, "name": "Notes", "kind": "local"],
                        ["id": "unexpected", "name": "Other", "kind": "ssh"]]
        XCTAssertEqual(DesktopWorkspace.projects(["read_only": false, "desktop_projects": projects]).map(\.id), [id])
        XCTAssertTrue(DesktopWorkspace.projects(["read_only": true, "desktop_projects": projects]).isEmpty)
        XCTAssertTrue(DesktopWorkspace.projects(["desktop_projects": projects]).isEmpty)
    }

    func testCompactToolOutputRequiresAlignedMetadata() {
        let rows: [[String: Any]] = [["kind": "tool", "call_id": "one", "output_available": true]]
        let meta = NativeEntryMeta.page(rows, count: 1)[0]
        XCTAssertEqual(meta?.callID, "one")
        XCTAssertEqual(meta?.outputAvailable, true)
        XCTAssertNil(NativeEntryMeta.page(rows, count: 2)[0])
    }
    func testOnlyOwnUnsteeredQueuePrefixCanMove() throws {
        func row(_ id: Int, own: Bool = true, steer: Bool = false) throws -> NativeQueueEntry {
            var fields: [String: Any] = ["index": id, "queue_entry_id": id, "preview": "Same", "steer": steer]
            if own { fields["original_request_id"] = "request-\(id)" }
            return try XCTUnwrap(NativeQueueEntry(fields))
        }
        let first = try row(1), second = try row(2), third = try row(3)
        XCTAssertTrue(third.canRunNext(in: [first, second, third]))
        XCTAssertFalse(first.canRunNext(in: [first, second]))
        XCTAssertFalse(second.canRunNext(in: [first, third]))
        XCTAssertFalse(try third.canRunNext(in: [first, row(2, own: false), third]))
        XCTAssertFalse(try third.canRunNext(in: [row(1, steer: true), third]))
    }

    func testMarkdownImagesAreScopedToProject() {
        let text = """
        ![Preview](assets/Generated%20preview.png)
        [Open](<./assets/Generated preview.png>)
        [Dark](images/dark.WEBP "Full size")
        [External](https://example.invalid/image.png)
        """
        let linked = RemoteImage.linkedFiles(in: text, scope: ["demo"])
        XCTAssertEqual(linked.map(\.location), [.file("assets/Generated preview.png"), .file("images/dark.WEBP")])
        XCTAssertTrue(linked.allSatisfy { $0.scope == ["demo"] && $0.method == "project.image" })
        for value in ["/tmp/output.png", "../outside.png", "%2e%2e/x.jpg", "dir/.hidden.png",
                      "file:///tmp/file.jpg", "//server/image.png", "a%5Cb.png", "a.png?token=x", "file.svg"] {
            XCTAssertNil(RemoteImage.projectPath(value))
        }
    }

    @MainActor func testCopiedScreenshotDecodesOnPrivatePasteboard() async throws {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 60)).image { ctx in
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 60))
        }
        board.setData(try XCTUnwrap(image.pngData()), forPasteboardType: "public.png")
        let editor = MessageTextView()
        editor.pasteboard = board
        editor.text = "Keep this draft"
        var reviews = 0
        editor.onPasteImage = { reviews += 1 }
        XCTAssertTrue(editor.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil))
        editor.paste(nil)
        XCTAssertEqual(reviews, 1)
        XCTAssertEqual(editor.text, "Keep this draft")
        let decoded = await MessageTextView.pastedImage(from: board)
        let screenshot = try XCTUnwrap(decoded)
        XCTAssertEqual(screenshot.size.width / screenshot.size.height, 2, accuracy: 0.01)
    }
}

final class TerminalInputTests: XCTestCase {
    func testSnippetStorageAndCommandSafety() {
        let first = ["connection", "project", "instance", "epoch", "terminal"]
        let other = ["connection", "project", "new", "new", "different"]
        XCTAssertEqual(CommandSnippet.storageKey(first), CommandSnippet.storageKey(other))
        XCTAssertNotEqual(CommandSnippet.storageKey(first), CommandSnippet.storageKey(["connection", "other", "i", "e", "t"]))
        XCTAssertNil(CommandSnippet.storageKey([]))
        XCTAssertTrue(CommandSnippet(name: "Check", command: "git status").valid)
        XCTAssertFalse(CommandSnippet(name: "Two", command: "one\ntwo").valid)
        XCTAssertFalse(CommandSnippet(name: "Control", command: "test\u{1b}").valid)
        XCTAssertEqual(TechnicalDictation.command("git status double dash short"), "git status --short")
        XCTAssertEqual(TechnicalDictation.command("forward slash tmp"), "/tmp")
    }

    func testReviewAndPromptNavigationStayScopedToLoadedLines() throws {
        let marks = PromptMark.marks(["## User\n\nOne", "## Assistant\n\nReply", "## User (checkpoint)\n\nTwo"], startingAt: 40)
        XCTAssertEqual(marks.map(\.id), [40, 42])
        XCTAssertEqual(marks.map(\.title), ["One", "Two"])
        let line = ReviewLine(id: 19, text: "+let result = value")
        let comment = ReviewComment(file: "App.swift", line: line, scope: ["fixture"], revision: "test")
        let next = try XCTUnwrap(comment.appending("Check this assignment", to: "Existing draft"))
        XCTAssertTrue(next.hasPrefix("Existing draft\n\nReview App.swift · diff line 19"))
        XCTAssertTrue(next.hasSuffix("Check this assignment"))
        XCTAssertNil(comment.appending("", to: ""))
        XCTAssertNil(comment.appending("comment", to: String(repeating: "x", count: PendingSend.maximumPromptBytes)))
    }

    func testTerminalZoomUsesTheSameSizesAsSettings() {
        XCTAssertEqual(TerminalDisplay.zoom(15, scale: 1.2), 18)
        XCTAssertEqual(TerminalDisplay.zoom(15, scale: 0.8), 12)
        XCTAssertEqual(TerminalDisplay.zoom(15, scale: 1.01), 15)
        XCTAssertEqual(TerminalDisplay.zoom(12, scale: 0.2), 12)
        XCTAssertEqual(TerminalDisplay.zoom(24, scale: 3), 24)
        XCTAssertEqual(TerminalDisplay.zoom(18, scale: .nan), 18)
    }

    @MainActor func testKeyboardDoesNotRewriteCommands() {
        let view = UITextView()
        TerminalSubmission.configure(view)
        XCTAssertEqual(view.autocapitalizationType, .none)
        XCTAssertEqual(view.autocorrectionType, .no)
        XCTAssertEqual(view.spellCheckingType, .no)
        XCTAssertEqual(view.smartDashesType, .no)
        XCTAssertEqual(view.smartQuotesType, .no)
        XCTAssertEqual(view.smartInsertDeleteType, .no)
        XCTAssertEqual(view.inlinePredictionType, .no)
    }

    func testCommandReviewAndUTF8Limit() {
        XCTAssertFalse(TerminalSubmission.requiresReview("git status --short"))
        XCTAssertTrue(TerminalSubmission.requiresReview("one\r\ntwo"))
        XCTAssertTrue(TerminalSubmission.requiresReview("\u{1b}[A"))
        XCTAssertEqual(TerminalSubmission.bytes("🙂", suffix: "\r"), 5)
        XCTAssertEqual(TerminalSubmission.bytes(String(repeating: "a", count: 16383), suffix: "\r"), TerminalSubmission.limit)
    }
}

final class SessionActivityTests: XCTestCase {
    func testMachinesSeparateSameSessionAndSearchIdleThreads() {
        let thread = NativeThread(id: "same", title: "Idle work", status: "Idle", currentTurnID: nil)
        let target = ZedTarget(id: "default", label: "Project", available: true,
                              instanceID: "editor", epoch: "one", sessions: [thread])
        let a = ConnectionProfile(name: "Office", route: .local, endpoint: "https://a.invalid", gatewayID: "a")
        let b = ConnectionProfile(name: "Laptop", route: .local, endpoint: "https://b.invalid", gatewayID: "b")
        let first = MachineSession(profile: a, target: target, thread: thread)
        let second = MachineSession(profile: b, target: target, thread: thread)
        XCTAssertNotEqual(first.key, second.key)
        XCTAssertFalse(first.matches(""))
        XCTAssertTrue(first.matches("office"))
        XCTAssertFalse(second.matches("office"))
        var changed = target
        changed.epoch = "two"
        XCTAssertFalse(changed.matches(target, thread: thread.id))
    }

    @MainActor func testProjectOrderIsLocalToGatewayAndAvailability() throws {
        let name = "ProjectOrder-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let library = SessionLibrary(defaults: defaults)
        let projects = ["a","b","c","d"].map { ZedTarget(id: $0, label: $0, available: $0 != "d") }
        library.visited("a", gateway: "one")
        library.visited("c", gateway: "one")
        library.toggleFavorite("d", gateway: "one")
        library.toggleFavorite("b", gateway: "one")
        let restored = SessionLibrary(defaults: defaults)
        XCTAssertEqual(restored.ranked(projects, gateway: "one").map(\.id), ["b","c","a","d"])
        XCTAssertEqual(restored.ranked(projects, gateway: "two").map(\.id), ["a","b","c","d"])
        restored.toggleFavorite("b", gateway: "one")
        XCTAssertEqual(restored.ranked(projects, gateway: "one").first?.id, "c")
    }

    func testErrorShortcutsUseToolStatusAndWidgetStatesDecode() throws {
        let meta = NativeEntryMeta.page([["kind": "tool", "status": "failed"],
                                         ["kind": "tool", "status": "canceled"],
                                         ["kind": "user", "status": "failed"]], count: 3)
        XCTAssertEqual(meta.map { $0?.toolFailed == true }, [true, false, false])
        let value = try JSONDecoder().decode(AgentActivityAttributes.ContentState.self, from: Data(#"{"phase":"approval"}"#.utf8))
        XCTAssertEqual(value.title, "Approval needed")
    }

    func testCurrentOnlyShowsDesktopSelectionOrWorkInProgress() throws {
        let rows = NativeThread.parse([
            ["thread_id": "retained", "status": "Idle", "desktop_selected": false, "had_error": true],
            ["thread_id": "selected", "status": "Idle", "desktop_selected": true],
            ["thread_id": "older-bridge", "status": "Idle"],
            ["thread_id": "busy", "status": "Generating"],
            ["thread_id": "approval", "approval_count": 1],
            ["thread_id": "input", "input_count": 1]
        ])
        func visible(_ filter: SessionFilter, live: Bool = true, archived: Bool = false) -> [String] {
            rows.filter {
                filter.includes($0, live: live, archived: archived, pinned: true, updated: true, saved: true)
            }.map(\.id)
        }
        XCTAssertEqual(visible(.current), ["selected", "busy", "approval", "input"])
        XCTAssertEqual(visible(.running), ["busy"])
        XCTAssertEqual(visible(.shared).count, 6)
        XCTAssertTrue(visible(.current, archived: true).isEmpty)
        XCTAssertEqual(visible(.running, archived: true), ["busy"])
        XCTAssertEqual(visible(.archived, archived: true).count, 6)
        XCTAssertTrue(visible(.saved, live: false, archived: true).isEmpty)
        XCTAssertTrue(visible(.current, live: false).isEmpty)
        XCTAssertTrue(visible(.shared, live: false).isEmpty)
        XCTAssertEqual(visible(.saved, live: false).count, 6)
    }

    func testAdaptiveConversationUsesAvailableWidthAndKeepsRoomForMessages() throws {
        XCTAssertNil(ConversationLayout.sidebarWidth(available: 430, compactHeight: false, accessibilityText: false))
        XCTAssertNil(ConversationLayout.sidebarWidth(available: 890, compactHeight: true, accessibilityText: false))
        XCTAssertNil(ConversationLayout.sidebarWidth(available: 890, compactHeight: false, accessibilityText: true))
        for width in [CGFloat(740), 840, 890, 1024] {
            let sidebar = try XCTUnwrap(ConversationLayout.sidebarWidth(available: width, compactHeight: false, accessibilityText: false))
            XCTAssertGreaterThanOrEqual(sidebar, 296)
            XCTAssertGreaterThan(width - sidebar, 440)
        }
    }

    @MainActor func testLocalDeletionClearsDraftAndLibraryForOnlyThisWorkspace() async throws {
        let name = "deletion-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let library = SessionLibrary(defaults: defaults)
        let session = SessionManager()
        session.loadDemoPreview()
        await session.select("demo-docs")
        session.contextPaths.insert("README.md")
        let key = SessionLibrary.key(profile: "demo", target: "demo-workspace", thread: "demo-docs")
        let other = SessionLibrary.key(profile: "demo", target: "other", thread: "demo-docs")
        library.toggle(key); library.toggleArchive(key); library.opened(key)
        library.toggle(other); library.opened(other)
        XCTAssertFalse(session.deleteLocalSession(key: other, target: "demo-workspace", thread: "demo-docs", library: library))
        XCTAssertTrue(session.deleteLocalSession(key: key, target: "demo-workspace", thread: "demo-docs", library: library))
        XCTAssertNil(session.selectedThreadID)
        XCTAssertFalse(session.hasDraftFiles("demo-docs"))
        XCTAssertTrue(session.threads.contains { $0.id == "demo-docs" })
        let restored = SessionLibrary(defaults: defaults)
        XCTAssertEqual(restored.removed, [key])
        XCTAssertEqual(restored.pins, [other])
        XCTAssertEqual(restored.recent, [other])
        XCTAssertNil(restored.openedAt[key])
        XCTAssertTrue(restored.archived.isEmpty)
        restored.restore(key)
        XCTAssertTrue(SessionLibrary(defaults: defaults).removed.isEmpty)
    }

    func testPartialOverviewOnlyRetainsMatchingLifetime() {
        let row = NativeThread(id: "same", title: "Saved", status: "Idle", currentTurnID: nil)
        let old = ZedTarget(id: "one", label: "Project", available: true, instanceID: "i", epoch: "e", sessions: [row])
        var next = ZedTarget(id: "one", label: "Project", available: true, instanceID: "i", epoch: "e")
        XCTAssertTrue(next.retainingSummary(from: old).stale)
        XCTAssertEqual(next.retainingSummary(from: old).sessions, [row])
        next.sessions = []
        XCTAssertEqual(next.retainingSummary(from: old).sessions, [])
        next.sessions = nil
        next.epoch = "restarted"
        XCTAssertNil(next.retainingSummary(from: old).sessions)
    }

    @MainActor func testOverviewScopesIdenticalSessionIDsAndSkipsOfflineRows() throws {
        let suite = "overview-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = SessionLibrary(defaults: defaults)
        var row: [String: Any] = ["thread_id": "shared", "last_sequence": 3, "approval_count": 1,
                                  "status": "Generating", "agent": ["kind": "external_acp", "name": "Fixture"]]
        var workspace: [String: Any] = ["target_id": "one", "label": "First", "available": true,
                                         "instance_id": "first", "epoch": "epoch", "threads": [row]]
        let target = try XCTUnwrap(ZedTarget.parse(workspace))
        let thread = try XCTUnwrap(target.sessions?.first)
        XCTAssertTrue(thread.isExternalACP)
        XCTAssertEqual(SessionActivity(thread), .approval)
        for id in ["one", "two"] {
            library.observe([thread], profile: "gateway", target: id, selected: nil)
        }
        row["last_sequence"] = 4
        library.observe(NativeThread.parse([row]), profile: "gateway", target: "two", selected: nil)
        XCTAssertEqual(library.updated, Set([SessionLibrary.key(profile: "gateway", target: "two", thread: "shared")]))
        workspace["available"] = false
        XCTAssertNil(ZedTarget.parse(workspace)?.sessions)
    }

    func testAuthoritativeAttentionRetryFailureAndUnknown() {
        var thread = NativeThread(id: "fixture", title: "Demo", status: "Unknown", currentTurnID: nil)
        XCTAssertEqual(SessionActivity(thread), .unknown)
        thread = NativeThread(id: "fixture", title: "Demo", status: "Idle", currentTurnID: nil)
        XCTAssertEqual(SessionActivity(thread), .ready)
        thread.failed = true; XCTAssertEqual(SessionActivity(thread), .failed)
        thread = NativeThread(id: "fixture", title: "Demo", status: "Generating", currentTurnID: nil, failed: true)
        XCTAssertEqual(SessionActivity(thread), .generating)
        thread.activity = NativeAgentActivity(phase: "compacting", label: "Compacting context", detail: nil)
        XCTAssertEqual(SessionActivity(thread), .compacting)
        thread.activity = NativeAgentActivity(phase: "running_tool", label: "Running tool", detail: "Search")
        XCTAssertEqual(SessionActivity(thread), .generating)
        thread.activity = NativeAgentActivity(phase: "waiting_for_approval", label: "Waiting for approval", detail: "Terminal")
        XCTAssertEqual(SessionActivity(thread), .approval)
        thread.activity = .ready
        thread.retrying = true; XCTAssertEqual(SessionActivity(thread), .retrying)
        thread.inputCount = 1; XCTAssertEqual(SessionActivity(thread), .input)
        thread.approvalCount = 2; XCTAssertEqual(SessionActivity(thread), .approval)
    }
    @MainActor func testPinsAreScopedAndActivityRequiresObservedChange() {
        let name = "zedlink.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let library = SessionLibrary(defaults: defaults)
        let key = SessionLibrary.key(profile: "a", target: "demo", thread: "id")
        let other = SessionLibrary.key(profile: "b", target: "demo", thread: "id")
        library.toggle(key); XCTAssertTrue(library.pins.contains(key)); XCTAssertFalse(library.pins.contains(other))
        XCTAssertTrue(SessionLibrary(defaults: defaults).pins.contains(key))
        var thread = NativeThread(id: "id", title: "Demo", status: "Idle", currentTurnID: nil)
        library.observe([thread], profile: "a", target: "demo", selected: nil)
        XCTAssertTrue(library.updated.isEmpty)
        thread = NativeThread(id: "id", title: "Demo", status: "Generating", currentTurnID: nil)
        library.observe([thread], profile: "a", target: "demo", selected: nil)
        XCTAssertTrue(library.updated.contains(key)); library.seen(key); XCTAssertTrue(library.updated.isEmpty)
    }

    @MainActor func testRecentlyOpenedKeepsGatewayScopeAndPersistsOrder() {
        let name = "zedlink.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let first = SessionLibrary.key(profile: "gateway-a", target: "project", thread: "same-thread")
        let other = SessionLibrary.key(profile: "gateway-b", target: "project", thread: "same-thread")
        let library = SessionLibrary(defaults: defaults)
        library.opened(first)
        library.opened(other)
        let date = Date(timeIntervalSince1970: 123456)
        library.opened(first, at: date)
        let restored = SessionLibrary(defaults: defaults)
        XCTAssertEqual(restored.recent, [first, other])
        XCTAssertEqual(restored.openedAt[first], date)
        for i in 0..<100 { restored.opened(String(i)) }
        XCTAssertEqual(restored.openedAt.count, 100)
        XCTAssertNil(restored.openedAt[first])
    }

    func testOfflineProjectDoesNotDisableAnotherWindowOrReuseItsSessionID() {
        let row = NativeThread(id: "same", title: "Review", status: "Idle", currentTurnID: nil)
        let offline = ZedTarget(id: "one", label: "app", available: false)
        let live = ZedTarget(id: "two", label: "app", available: true, instanceID: "zed", epoch: "1", sessions: [row])
        let all = [offline, live]
        XCTAssertNotEqual(offline.displayName(in: all), live.displayName(in: all))
        XCTAssertTrue(all.contains { $0.matches(live, thread: row.id) })
        XCTAssertFalse(offline.matches(live, thread: row.id))
        XCTAssertFalse(live.matches(live, thread: "hidden"))
        var changed = live
        changed.epoch = "2"
        XCTAssertFalse(changed.matches(live, thread: row.id))
        changed = live
        changed.stale = true
        XCTAssertFalse(changed.matches(live, thread: row.id))
    }
}

final class InputFormTests: XCTestCase {
    private func field(_ type: String = "string", required: Bool = true, choices: [String] = []) -> NativeElicitationField {
        NativeElicitationField(id: "value", title: "Value", type: type, required: required, choices: choices)
    }
    private func submit(_ field: NativeElicitationField, _ value: String? = nil) throws -> [String: Any] {
        try ElicitationForm.content([field], values: value.map { ["value": $0] } ?? [:], selections: [:])
    }
    func testUntouchedDisplayedChoiceAndDefaultAreSubmitted() throws {
        var choice = field(choices: ["local", "remote"])
        XCTAssertEqual(ElicitationForm.value(choice, values: [:]), "local")
        XCTAssertEqual(try submit(choice)["value"] as? String, "local")
        choice.defaultValue = "remote"
        XCTAssertEqual(try submit(choice)["value"] as? String, "remote")
        XCTAssertThrowsError(try submit(choice, "unadvertised"))
    }
    func testOptionalOmissionAndRequiredFalse() throws {
        XCTAssertTrue(try submit(field(required: false, choices: ["a"])).isEmpty)
        XCTAssertEqual(try submit(field("boolean"))["value"] as? Bool, false)
        XCTAssertTrue(try submit(field("boolean", required: false)).isEmpty)
        XCTAssertThrowsError(try submit(field(), "  "))
    }
    func testNumericTypesAndValidation() throws {
        var number = field("number"); number.minimum = 1; number.maximum = 3
        XCTAssertEqual(try submit(number, "2.5")["value"] as? Double, 2.5)
        for value in ["NaN", "Infinity", "text", "0", "4"] { XCTAssertThrowsError(try submit(number, value)) }
        XCTAssertEqual(try submit(field("integer"), "2")["value"] as? Int, 2)
        XCTAssertThrowsError(try submit(field("integer"), "2.5"))
    }
    func testMultipleChoicesAndArrayDefaults() throws {
        let array = field("array", choices: ["a", "b", "c"])
        XCTAssertEqual(try ElicitationForm.content([array], values: [:], selections: ["value": ["c", "a"]])["value"] as? [String], ["a", "c"])
        var defaults = field("array"); defaults.defaultValue = "[\"b\",\"a\",\"b\"]"
        XCTAssertEqual(ElicitationForm.value(defaults, values: [:]), "b, a, b")
        XCTAssertEqual(try submit(defaults)["value"] as? [String], ["b", "a", "b"])
        XCTAssertThrowsError(try submit(array))
    }
    func testUnicodeLengthAndUnsupportedTypes() throws {
        var text = field(); text.minLength = 1; text.maxLength = 1
        XCTAssertEqual(try submit(text, "😀")["value"] as? String, "😀")
        XCTAssertThrowsError(try submit(text, "ab"))
        XCTAssertThrowsError(try submit(field("object"), "{}"))
    }
}

final class ReviewNavigationTests: XCTestCase {
    func testMatchPositionWrapAndQueryReplacement() {
        var index = ReviewIndex("Alpha\nbeta\nALPHA")
        index.find("alpha")
        XCTAssertEqual(index.matches, [1, 3]); XCTAssertEqual(index.hits, Set([1, 3]))
        XCTAssertEqual(ReviewIndex.nextMatch(0, delta: -1, count: 2), 1)
        XCTAssertEqual(ReviewIndex.nextMatch(1, delta: 1, count: 2), 0)
        index.find("beta"); XCTAssertEqual(index.matches, [2]); XCTAssertEqual(index.hits, [2])
        index.find(""); XCTAssertTrue(index.hits.isEmpty)
        XCTAssertEqual(ReviewIndex.nextMatch(0, delta: -1, count: 0), 0)
    }
    func testDiffSectionsIncludeDeletedFiles() {
        let index = ReviewIndex("diff --git a/a.rs b/a.rs\n--- a/a.rs\n+++ b/a.rs\n+new\ndiff --git a/b.rs b/b.rs\n--- a/b.rs\n+++ /dev/null\n-old")
        XCTAssertEqual(index.sections.map(\.id), [1, 5])
        XCTAssertEqual(index.sections.map(\.title), ["a.rs", "b.rs"])
    }
    func testConnectionGuidanceDoesNotMisclassifyModelErrors() {
        XCTAssertNil(ConnectionHelp.forMessage("Model context length exceeded"))
        XCTAssertEqual(ConnectionHelp.forMessage(GatewayFailure.changedIdentity.localizedDescription)?.action, .connections)
        XCTAssertEqual(ConnectionHelp.forMessage(GatewayFailure.native("INSTANCE_UNAVAILABLE").localizedDescription)?.action, .retry)
    }
}

final class NativeContentTests: XCTestCase {
    @MainActor
    func testProfileStoreKeepsIdentityForTheSameGatewayAddress() {
        let original = ConnectionProfile(name: "Zed", route: .tailscale,
            endpoint: "https://old.example", gatewayID: "FIXTURE-GATEWAY")
        let updated = ProfileStore.profileForSave(ConnectionProfile(name: "Zed renamed", route: .tailscale,
            endpoint: "https://old.example/", gatewayID: "fixture-gateway"),
            among: [original])
        XCTAssertEqual(updated.id, original.id)
        XCTAssertEqual(updated.name, "Zed renamed")
    }

    @MainActor
    func testProfileStoreKeepsAnotherRouteToTheSameGateway() {
        let original = ConnectionProfile(name: "Tailscale", route: .tailscale,
            endpoint: "https://zed.tailnet.example", gatewayID: "FIXTURE-GATEWAY")
        let alternate = ConnectionProfile(name: "Local", route: .local,
            endpoint: "https://zed.lan.example", gatewayID: "fixture-gateway")
        let saved = ProfileStore.profileForSave(alternate, among: [original])
        XCTAssertNotEqual(saved.id, original.id)
        XCTAssertEqual(saved.endpoint, alternate.endpoint)
    }

    @MainActor
    func testDeliveryFollowsGatewayAcrossRoutesWithoutPersistingPayload() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let lan = ConnectionProfile(name: "LAN", route: .local, endpoint: "https://lan.invalid", gatewayID: "ABC")
        let vpn = ConnectionProfile(name: "VPN", route: .wireGuard, endpoint: "https://vpn.invalid", gatewayID: "abc")
        let other = ConnectionProfile(name: "Other", route: .local, endpoint: "https://other.invalid", gatewayID: "def")
        for route in [lan, vpn] {
            let receipt = PendingSend(id: route.name, instanceID: "instance", epoch: "epoch", threadID: "t", text: "private")
            defaults.set(try JSONEncoder().encode(receipt), forKey: "zedlink.pending.\(route.id).project")
        }
        DeliveryReceipts.migrate([lan, vpn], defaults: defaults)
        let receipts = DeliveryReceipts.load(vpn, "project", defaults: defaults)
        XCTAssertEqual(receipts.map(\.id), ["LAN", "VPN"])
        XCTAssertTrue(receipts.allSatisfy { $0.text == nil })
        XCTAssertTrue(DeliveryReceipts.load(other, "project", defaults: defaults).isEmpty)
        XCTAssertTrue(DeliveryReceipts.load(lan, "another", defaults: defaults).isEmpty)
        DeliveryReceipts.remove("LAN", vpn, "project", defaults: defaults)
        ProfileStore.forgetSessionData(lan, lastRoute: false, defaults: defaults)
        XCTAssertEqual(DeliveryReceipts.load(vpn, "project", defaults: defaults).first?.id, "VPN")
        ProfileStore.forgetSessionData(vpn, lastRoute: true, defaults: defaults)
        XCTAssertTrue(DeliveryReceipts.load(vpn, "project", defaults: defaults).isEmpty)
    }

    @MainActor
    func testRemovingProfileOnlyForgetsItsDraftsAndLastSharedSelection() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = ConnectionProfile(name: "Local", route: .local, endpoint: "https://demo.invalid", gatewayID: "DEMO")
        let commands = try XCTUnwrap(CommandSnippet.storageKey([profile.id.uuidString, "a", "i", "e", "term"]))
        let local = ["zedlink.draft.\(profile.id).a.t", "zedlink.pending.\(profile.id).a", "zedlink.target.\(profile.id)",
                     commands, "zedlink.terminal.\(profile.id).a.i.e", "zedlink.terminalDraft.\(profile.id).a.i.e.term",
                     "zedlink.terminalCreate.\(profile.id).a.i.e.t"]
        let shared = "zedlink.selected.demo.a"
        let other = "zedlink.draft.\(UUID()).a.t"
        let preserved = [other, "zedlink.commands.\(UUID()).a", "zedlink.terminalPalette"]
        for key in local + [shared] + preserved { defaults.set("fixture", forKey: key) }
        ProfileStore.forgetSessionData(profile, lastRoute: false, defaults: defaults)
        for key in local { XCTAssertNil(defaults.object(forKey: key)) }
        XCTAssertNotNil(defaults.object(forKey: shared))
        ProfileStore.forgetSessionData(profile, lastRoute: true, defaults: defaults)
        XCTAssertNil(defaults.object(forKey: shared))
        for key in preserved { XCTAssertNotNil(defaults.object(forKey: key)) }
    }

    func testQueueRowsUseStableHandlesAndKeepLegacyEntriesReadOnly() throws {
        let entry = try XCTUnwrap(NativeQueueEntry(["index": 2, "queue_entry_id": 7, "preview": " ",
                                                    "original_request_id": "request", "steer": true]))
        XCTAssertEqual(entry.id, 7)
        XCTAssertEqual(entry.originalRequestID, "request")
        XCTAssertEqual(entry.preview, "Attachment")
        XCTAssertTrue(entry.steer)
        let legacy = try XCTUnwrap(NativeQueueEntry(["index": 0, "preview": "Earlier editor"]))
        XCTAssertNil(legacy.queueEntryID)
        XCTAssertNil(legacy.originalRequestID)
    }

    func testOnlyMatchingNativeEvidenceResolvesUncertainDelivery() {
        let pending = PendingSend(id: "request", instanceID: "instance", epoch: "epoch", threadID: "a", text: "hello")
        var status: [String: Any] = ["known": true, "thread_id": "a", "native_request_id": "device:request",
                                     "outcome": "unknown", "entry_index": 4]
        XCTAssertNil(pending.confirmedDelivery(status))
        status["submission_accepted"] = true
        XCTAssertNotNil(pending.confirmedDelivery(status))
        status["thread_id"] = "b"
        XCTAssertNil(pending.confirmedDelivery(status))
        status["thread_id"] = "a"
        status["native_request_id"] = "device:different"
        XCTAssertNil(pending.confirmedDelivery(status))
        status["native_request_id"] = "device:request"
        status["submission_accepted"] = false
        status["outcome"] = "queued"
        XCTAssertFalse(pending.confirmedImmediateDelivery(status))
        XCTAssertNil(pending.confirmedDelivery(status))
        status["queue_entry_id"] = 0
        XCTAssertTrue(pending.confirmedImmediateDelivery(status))
        status["native_request_id"] = "device:different"
        XCTAssertFalse(pending.confirmedImmediateDelivery(status))
        status["native_request_id"] = "device:request"
        XCTAssertNotNil(pending.confirmedDelivery(status))
        status["outcome"] = "removed"
        XCTAssertNotNil(pending.confirmedDelivery(status))
        status["known"] = false
        XCTAssertNil(pending.confirmedDelivery(status))
    }

    func testAssistantSeparatesPublishedReasoningFromAnswer() {
        let entry = NativeEntryPresentation("""
        ## Assistant

        <thinking>
        Inspecting the native thread
        </thinking>

        The answer is ready.
        """, index: 3)

        XCTAssertEqual(entry.kind, .assistant)
        XCTAssertEqual(entry.reasoning, ["Inspecting the native thread"])
        XCTAssertEqual(entry.body, "The answer is ready.")
    }

    func testStreamingReasoningWithoutClosingTagIsVisible() {
        let entry = NativeEntryPresentation("## Assistant\n\n<thinking>\nStill working", index: 0)
        XCTAssertEqual(entry.reasoning, ["Still working"])
        XCTAssertTrue(entry.body.isEmpty)
    }

    func testToolOutputCannotSupplyAMissingStatus() {
        let entry = NativeEntryPresentation("**Tool Call: Read**\n\nStatus: Completed", index: 0)
        XCTAssertNil(entry.toolStatus)
        XCTAssertTrue(entry.body.contains("Status: Completed"))
    }

    func testToolMetadataUsesNativeProjection() {
        let entry = NativeEntryPresentation("""
        **Tool Call: Run tests**
        Status: InProgress

        Terminal:
        ```
        cargo test
        ```
        """, index: 1)

        XCTAssertEqual(entry.kind, .tool)
        XCTAssertEqual(entry.toolName, "Run tests")
        XCTAssertEqual(entry.toolStatus, "InProgress")
    }
}

final class MobileReviewTests: XCTestCase {
    func testUnifiedDiffSeparatesFileHeadersFromChanges() {
        let lines = ReviewLine.lines("diff --git a/demo.rs b/demo.rs\n--- a/demo.rs\n+++ b/demo.rs\n@@ -1 +1 @@\n-old\n+new\n unchanged")
        XCTAssertEqual(lines.map(\.id), Array(1...7))
        XCTAssertTrue(lines.prefix(4).allSatisfy { $0.kind == .header })
        XCTAssertEqual(lines[4].kind, .removed)
        XCTAssertEqual(lines[5].kind, .added)
        XCTAssertEqual(lines[6].kind, .plain)
    }

    func testRestoredUnknownSendContainsIdentityButNoReplayPayload() throws {
        var pending = PendingSend(id: "fixture-request", instanceID: "fixture-instance", epoch: "fixture-epoch", threadID: "fixture-thread", text: "draft")
        pending.contextPaths = ["src/demo.rs"]
        pending.attachments = [PromptAttachment(name: "image.jpg", mimeType: "image/jpeg", data: Data([1, 2, 3]))]
        let saved = try JSONEncoder().encode(pending)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        XCTAssertEqual(Set(object.keys), Set(["id", "instanceID", "epoch", "threadID"]))
        let restored = try JSONDecoder().decode(PendingSend.self, from: saved)
        XCTAssertEqual(restored.id, pending.id)
        XCTAssertNil(restored.text)
        XCTAssertTrue(restored.attachments.isEmpty)
        XCTAssertTrue(restored.contextPaths.isEmpty)
    }

    @MainActor
    func testImagePreparationCreatesBoundedJPEG() throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 2400, height: 1200), format: format)
        let image = renderer.image { context in
            UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 2400, height: 1200))
        }
        let original = try XCTUnwrap(image.pngData())
        XCTAssertNil(DraftPhoto.decode(Data([1, 2, 3])))
        let preview = try XCTUnwrap(DraftPhoto.decode(original))
        XCTAssertEqual(preview.size.width, 1600)
        XCTAssertEqual(preview.size.height, 800)
        let data = try XCTUnwrap(promptJPEG(preview))
        XCTAssertLessThanOrEqual(data.count, 1024 * 1024)
        let decoded = try XCTUnwrap(UIImage(data: data))
        XCTAssertLessThanOrEqual(max(decoded.size.width, decoded.size.height), 1600)
        XCTAssertEqual(Array(data.prefix(2)), [0xff, 0xd8])
    }

    #if DEBUG
    @MainActor
    func testDraftPhotosStayWithTheOriginalConversation() async throws {
        let session = SessionManager()
        session.loadDemoPreview()
        await session.select("demo-docs")
        let scope = session.operationScope
        let image = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { _ in }
        let data = try XCTUnwrap(promptJPEG(image))
        XCTAssertNil(session.attachImage(data, replacing: nil, scope: scope))
        let first = try XCTUnwrap(session.attachments.first)
        XCTAssertNil(session.attachImage(data, replacing: first.id, scope: scope))
        XCTAssertEqual(session.attachments.count, 1)
        XCTAssertNotNil(session.attachImage(data, replacing: first.id, scope: scope))
        XCTAssertFalse(session.needsCaption)
        XCTAssertFalse(session.canSend)
        let edited = session.attachments
        session.contextPaths.insert("README.md")
        await session.select("demo-nav")
        XCTAssertNotNil(session.attachImage(data, replacing: nil, scope: scope))
        XCTAssertTrue(session.hasDraftFiles("demo-docs"))
        XCTAssertFalse(session.hasDraftFiles("demo-nav"))
        let other = ZedTarget(id: "demo-api", label: "Other", available: true, instanceID: "demo-notes", epoch: "demo-epoch")
        XCTAssertFalse(session.hasDraftFiles("demo-docs", in: other))
        let retired = ZedTarget(id: "demo-workspace", label: "Original", available: true, instanceID: "demo-notes", epoch: "old")
        XCTAssertFalse(session.hasDraftFiles("demo-docs", in: retired))
        XCTAssertTrue(session.attachments.isEmpty)
        XCTAssertTrue(session.contextPaths.isEmpty)
        await session.select("demo-docs")
        XCTAssertEqual(session.attachments, edited)
        XCTAssertEqual(session.contextPaths, ["README.md"])
        session.loadDemoPreview()
        await session.select("demo-docs")
        XCTAssertTrue(session.attachments.isEmpty)
        XCTAssertTrue(session.contextPaths.isEmpty)
    }
    #endif

    func testPromptLengthUsesTheBytesThatReachDesktopZed() {
        let limit = String(repeating: "é", count: 1500)
        XCTAssertEqual(PendingSend.promptBytes(" " + limit + "\n"), PendingSend.maximumPromptBytes)
        XCTAssertEqual(PendingSend.promptBytes(limit + "🙂"), PendingSend.maximumPromptBytes + 4)
    }

    func testAttachmentPreflightChecksBridgeModelAndEncodedSize() {
        let image = PromptAttachment(name: "sample.jpg", mimeType: "image/jpeg", data: Data(repeating: 255, count: 800_000))
        var request = PendingSend(id: "request", instanceID: "instance", epoch: "epoch", threadID: "thread",
                                  text: "", attachments: [image])
        XCTAssertNil(request.attachmentIssue(imageOnly: true, supportsImages: true))
        XCTAssertNotNil(request.attachmentIssue(imageOnly: false, supportsImages: true))
        XCTAssertNotNil(request.attachmentIssue(imageOnly: true, supportsImages: false))
        request.contextPaths = ["sample.txt"]
        XCTAssertNotNil(request.attachmentIssue(imageOnly: true, supportsImages: true))
        request.text = "What is in this photo?"
        XCTAssertNil(request.attachmentIssue(imageOnly: false, supportsImages: nil))
        request.attachments.append(image)
        XCTAssertNotNil(request.attachmentIssue(imageOnly: true, supportsImages: true))
        request.attachments = [image]
        request.text = String(repeating: "é", count: 1501)
        XCTAssertNotNil(request.attachmentIssue(imageOnly: true, supportsImages: true))
    }

    func testPageLinksUseOnlyLiteralWebLoopbackAddresses() throws {
        let text = "[Demo](http://localhost:5173/app) localhost:5173/app and https://127.0.0.1:8443/ or http://[::1]:8080/."
        let pages = LocalPage.links(in: text)
        XCTAssertEqual(pages.map(\.absoluteString), ["http://localhost:5173/app", "https://127.0.0.1:8443/", "http://[::1]:8080/"])
        XCTAssertTrue(LocalPage.links(in: "localhost http://localhost.example/ https://user@localhost:8080/ http://localhost:99999 file://localhost/a").isEmpty)
        let first = try XCTUnwrap(pages.first)
        let source = RemoteImage(scope: ["fixture"], location: .page(first))
        XCTAssertEqual(source.method, "page.preview")
        XCTAssertEqual(source.params["url"] as? String, first.absoluteString)
    }

    func testTextOnlySubmissionDoesNotRequestAttachmentCapability() {
        let pending = PendingSend(id: "fixture-request", instanceID: "fixture-instance", epoch: "fixture-epoch", threadID: "fixture-thread", text: "draft")
        XCTAssertNil(pending.submissionParams["uploads"])
        XCTAssertNil(pending.submissionParams["context_paths"])
        XCTAssertEqual(pending.submissionParams["text"] as? String, "draft")
    }

    func testPendingPayloadDoesNotChangeWhenDraftAttachmentsChange() {
        let image = PromptAttachment(name: "image.jpg", mimeType: "image/jpeg", data: Data([1, 2]))
        var draft = [image]
        let pending = PendingSend(id: "fixture-request", instanceID: "fixture-instance", epoch: "fixture-epoch", threadID: "fixture-thread", text: "draft", contextPaths: ["src/demo.rs"], attachments: draft)
        draft.removeAll()
        XCTAssertEqual(pending.attachments, [image])
        XCTAssertEqual(pending.attachments[0].payload["data"] as? String, "AQI=")
    }
}

final class MarkdownRenderingTests: XCTestCase {
    @MainActor
    func testLightThemeTextAndAccentContrast() {
        let traits = UITraitCollection(userInterfaceStyle: .light)
        func luminance(_ color: Color) -> Double {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            XCTAssertTrue(UIColor(color).resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha))
            func linear(_ component: CGFloat) -> Double {
                let value = Double(component)
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red * alpha + 1 - alpha) + 0.7152 * linear(green * alpha + 1 - alpha) + 0.0722 * linear(blue * alpha + 1 - alpha)
        }
        for color in [ZLTheme.ink, ZLTheme.muted, ZLTheme.focus, ZLTheme.healthy, ZLTheme.warning, ZLTheme.danger] {
            XCTAssertGreaterThanOrEqual(1.05 / (luminance(color) + 0.05), 4.5)
        }
    }

    func testParagraphsAndNestedListMarkersRemainSeparate() {
        XCTAssertEqual(MarkdownDocument.parse("Intro\ncontinued\n\n## List\n- **Bold**\n  - Nested `code`\n1. First\n\nFinal paragraph"), [
            .paragraph("Intro\ncontinued"), .heading(2, "List"), .item("•", 0, "**Bold**"),
            .item("•", 2, "Nested `code`"), .item("1.", 0, "First"), .paragraph("Final paragraph")
        ])
    }
    func testAlignedTablePreservesEmptyAndEscapedCells() {
        XCTAssertEqual(MarkdownDocument.parse("| Feature | Status | Notes |\n| :--- | :---: | ---: |\n| Bullets | ✅ | a\\|b |\n| Files | | `x|y` |"), [
            .table(["Feature", "Status", "Notes"], [["Bullets", "✅", "a|b"], ["Files", "", "`x|y`"]], [.leading, .center, .trailing])
        ])
    }
    func testStreamingFencedCodeStaysLiteral() {
        XCTAssertEqual(MarkdownDocument.parse("```rust\n- literal\n| not a table |"), [.code("rust", "- literal\n| not a table |")])
        XCTAssertEqual(MarkdownDocument.parse("~~~\nhello\n~~~\nAfter"), [.code("", "hello"), .paragraph("After")])
    }
    func testListContinuationAndMalformedTableRemainReadable() {
        XCTAssertEqual(MarkdownDocument.parse("a | b\n-- | nope"), [.paragraph("a | b\n-- | nope")])
        XCTAssertEqual(MarkdownDocument.parse("- long\n  continued\n- next"), [.item("•", 0, "long\ncontinued"), .item("•", 0, "next")])
    }
}

final class NativeAgentErrorTests: XCTestCase {
    func testContextAndConnectionFailuresKeepNativeDetails() {
        for message in ["Input too long (~76332 tokens, max 65536). Shorten your context.", "Connection refused by model server"] {
            let decoded = NativeAgentError(snapshot: ["agent_error": ["kind": "model_error", "title": "An error happened", "message": message, "retrying": false]])
            XCTAssertEqual(decoded?.message, message)
            XCTAssertEqual(decoded?.kind, "model_error")
            XCTAssertEqual(decoded?.retrying, false)
        }
    }
    func testFallbackRetryAndRecovery() {
        XCTAssertNotNil(NativeAgentError(snapshot: ["had_error": true]))
        XCTAssertNil(NativeAgentError(snapshot: ["had_error": false, "agent_error": NSNull()]))
        XCTAssertNil(NativeAgentError(snapshot: ["agent_error": ["title": 42, "message": "invalid"]]))
        XCTAssertEqual(NativeAgentError(snapshot: ["agent_error": ["title": "Retry", "message": "Busy", "retrying": true]])?.retrying, true)
    }
}

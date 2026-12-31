import XCTest
import UIKit

/// Isolated presentation fixture, never evidence of native agent integration.
final class SessionsPreviewUITests: XCTestCase {
    func testDashboardSearchOpensSelectedConversation() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo"]
        app.launch()
        let dashboard = app.buttons["session-dashboard"]
        XCTAssertTrue(dashboard.waitForExistence(timeout: 10))
        dashboard.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("navigation")
        let match = app.buttons["dashboard-demo-nav"]
        XCTAssertTrue(match.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["dashboard-demo-docs"].exists)
        capture("Dashboard-search-demo", in: app)
        match.tap()
        XCTAssertTrue(app.textViews["composer"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["stop-current-turn"].exists)
    }

    func testInboxShowsPendingAndRecentAlertsAcrossProjects() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo"]
        app.launch()
        let inbox = app.tabBars.buttons["Activity"]
        XCTAssertTrue(inbox.waitForExistence(timeout: 10))
        inbox.tap()
        XCTAssertTrue(app.navigationBars["Activity"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Orbit API · Hermes Agent"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Orbit Notes · Claude Code"].firstMatch.exists)
        capture("Activity-inbox-demo", in: app)
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("Hermes")
        XCTAssertTrue(app.staticTexts["Orbit Notes · Claude Code"].firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Orbit API · Hermes Agent"].firstMatch.exists)
        let dismissSearch = app.navigationBars["Activity"].buttons.matching(
            NSPredicate(format: "label IN %@", ["Close", "Cancel"])
        ).firstMatch
        XCTAssertTrue(dismissSearch.waitForExistence(timeout: 5))
        dismissSearch.tap()
        // The chart and attention rows can push recent alerts out of the lazy list.
        let notice = app.buttons["inbox-notice-" + String(repeating: "a", count: 64)]
        for _ in 0..<4 where !notice.exists { app.swipeUp() }
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        capture("Activity-recent-alerts-demo", in: app)
        app.tabBars.buttons["Sessions"].tap()
        XCTAssertTrue(app.navigationBars["Sessions"].waitForExistence(timeout: 5))
    }

    func testDashboardNavigatesToActivity() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo"]
        app.launch()
        let dashboard = app.buttons["session-dashboard"]
        XCTAssertTrue(dashboard.waitForExistence(timeout: 10))
        dashboard.tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 5))
        capture("Dashboard-demo", in: app)
        app.buttons["Review activity"].tap()
        XCTAssertTrue(app.navigationBars["Activity"].waitForExistence(timeout: 5))
    }

    func testNewSessionUsesToolbarAndShowsWorkspace() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo", "-zedlink.appearance", "light"]
        app.launch()
        let create = app.navigationBars["Sessions"].buttons["new-session"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(identifier: "new-session").count, 1)
        XCTAssertFalse(app.buttons["Refresh sessions"].exists)
        XCTAssertFalse(app.buttons["New Agent session"].exists)
        let firstSession = app.staticTexts["Review deployment changes"]
        XCTAssertTrue(firstSession.exists)
        XCTAssertLessThan(firstSession.frame.midY, app.frame.maxY)
        capture("Sessions-demo-light", in: app)
        create.tap()
        XCTAssertTrue(app.navigationBars["New Session"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["new-session-workspace"].exists)
        XCTAssertFalse(app.buttons["Create"].isEnabled)
        capture("New-session-demo-light", in: app)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(create.waitForExistence(timeout: 5))
    }

    func testChooseProjectPreservesNewSessionTitle() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo"]
        app.launch()
        let create = app.buttons["new-session"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        create.tap()
        let title = app.textFields["new-session-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText("Review setup")
        app.buttons["new-session-workspace"].tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("api")
        let project = app.buttons["choose-project-demo-api"]
        XCTAssertTrue(project.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["choose-project-demo-workspace"].exists)
        capture("Switch-project-demo", in: app)
        project.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, "Review setup")
        XCTAssertTrue(app.buttons["new-session-workspace"].label.contains("Orbit API"))
        XCTAssertTrue(app.navigationBars["New Session"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Create"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Create"].isEnabled)
        XCTAssertFalse(app.searchFields.firstMatch.exists)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        capture("New-session-after-project-search", in: app)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(create.waitForExistence(timeout: 5))
    }

    func testWorkspaceSearchUsesProjectAndKeepsSessionIDsSeparate() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo"]
        app.launch()
        let active = app.buttons["thread-demo-review"]
        XCTAssertTrue(active.waitForExistence(timeout: 10))
        let projects = app.buttons["session-project-filter"]
        projects.tap()
        app.buttons["Orbit API"].firstMatch.tap()
        XCTAssertTrue(active.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["shared-thread-demo-api-demo-review"].exists)
        projects.tap()
        app.buttons["All projects"].firstMatch.tap()
        XCTAssertTrue(active.waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["session-query"].exists)
        app.buttons["session-search"].tap()
        let search = app.textFields["session-query"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Orbit API")
        XCTAssertTrue(active.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["shared-thread-demo-api-demo-review"].exists)
        XCTAssertTrue(app.staticTexts["Orbit API · Hermes Agent"].exists)
    }

    func testFiltersPinsAndDemoIdentity() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo", "-zedlink.appearance", "dark"]
        app.launch()
        XCTAssertTrue(app.staticTexts["DEMO PREVIEW · Sample sessions, no live connection"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Review deployment changes"].exists)
        XCTAssertTrue(app.buttons["session-filter-Current"].isSelected)
        XCTAssertFalse(app.buttons["thread-demo-failed"].exists)
        app.buttons["session-filter-Shared"].tap()
        XCTAssertTrue(app.buttons["thread-demo-failed"].exists)
        app.buttons["session-filter-Running"].tap()
        XCTAssertTrue(app.staticTexts["Improve project navigation"].exists)
        XCTAssertFalse(app.staticTexts["Review deployment changes"].exists)
        app.buttons["pin-demo-nav"].tap()
        app.buttons["session-filter-more"].tap()
        app.buttons["Pinned"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Improve project navigation"].exists)
        app.buttons["pin-demo-nav"].tap()
        XCTAssertTrue(app.staticTexts["No matching sessions"].exists)
        app.buttons["Show shared sessions"].tap()
        XCTAssertTrue(app.staticTexts["Review deployment changes"].exists)
        XCTAssertTrue(app.staticTexts["Improve project navigation"].exists)
        app.buttons["session-filter-Current"].tap()
        capture("Sessions-demo-dark", in: app)
    }

    func testSessionSwipeArchiveRestoreAndCancelDelete() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo"]
        app.launch()
        let row = app.buttons["thread-demo-docs"]
        XCTAssertTrue(app.buttons["session-filter-Current"].waitForExistence(timeout: 10))
        if !row.isHittable { app.swipeUp() }
        row.swipeRight()
        if app.buttons["Archive"].firstMatch.exists { app.buttons["Archive"].firstMatch.tap() }
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        app.swipeDown()
        app.buttons["session-filter-more"].tap()
        app.buttons["Archived on this device"].firstMatch.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.swipeRight()
        if app.buttons["Restore"].firstMatch.exists { app.buttons["Restore"].firstMatch.tap() }
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        app.buttons["session-filter-Current"].tap()
        if !row.isHittable { app.swipeUp() }
        row.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(row.exists)
    }

    func testResizingKeepsTheConversationAndComposerDraft() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo"]
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launch()
        let row = app.buttons["thread-demo-docs"]
        XCTAssertTrue(app.buttons["session-filter-Current"].waitForExistence(timeout: 10))
        if !row.isHittable { app.swipeUp() }
        row.tap()
        let composer = app.descendants(matching: .any)["composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap()
        composer.typeText("Keep this draft")
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            XCTAssertTrue(composer.waitForExistence(timeout: 5))
            XCTAssertEqual(composer.value as? String, "Keep this draft")
            XCTAssertTrue(app.frame.contains(composer.frame))
        }
    }

    func testBusyComposerKeepsStopSeparateFromFollowUp() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo"]
        app.launch()
        let row = app.buttons["thread-demo-nav"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertTrue(row.isEnabled)
        if !row.isHittable { app.swipeUp() }
        row.tap()
        let field = app.textViews["composer"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Check the screenshots first.\nThen review the UI.")
        let followUp = app.buttons["send-prompt"]
        let stop = app.buttons["stop-current-turn"]
        XCTAssertTrue(followUp.exists && stop.exists)
        XCTAssertEqual(followUp.label, "Queue follow-up")
        XCTAssertFalse(followUp.frame.intersects(stop.frame))
        XCTAssertGreaterThanOrEqual(followUp.frame.width, 44)
        XCTAssertTrue((field.value as? String ?? "").contains("\nThen review"))
        XCTAssertFalse(followUp.isEnabled)
        XCTAssertFalse(stop.isEnabled)
        capture("Composer-busy-demo", in: app)
    }

    func testReviewEditAndRemoveDraftPhoto() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo", "--zedlink-sample-photo"]
        app.launch()
        let row = app.buttons["thread-demo-docs"]
        XCTAssertTrue(app.buttons["session-filter-Current"].waitForExistence(timeout: 10))
        if !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let photo = app.buttons["composer-add-image"]
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        photo.tap()
        let attach = app.buttons["attach-photo"]
        XCTAssertTrue(attach.waitForExistence(timeout: 5))
        capture("Review-photo-demo", in: app)
        attach.tap()
        let edit = app.buttons["edit-attachment"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["send-prompt"].isEnabled)
        capture("Conversation-photo-demo", in: app)
        edit.tap()
        XCTAssertTrue(attach.waitForExistence(timeout: 5))
        attach.tap()
        XCTAssertTrue(attach.waitForNonExistence(timeout: 10))
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "edit-attachment").count, 1)
        let remove = app.buttons["remove-attachment"]
        XCTAssertTrue(remove.isHittable)
        XCTAssertGreaterThanOrEqual(remove.frame.width, 44)
        XCTAssertLessThanOrEqual(edit.frame.maxX, remove.frame.minX + 1)
        remove.tap()
        XCTAssertTrue(edit.waitForNonExistence(timeout: 5))
    }

    func testOpenAndCloseImage() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-image-demo"]
        app.launch()
        let thumbnail = app.buttons["Image from message 1"]
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 10))
        thumbnail.tap()
        XCTAssertTrue(app.buttons["Save or share"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 5))
    }

    func testModelSearchAndReasoningChoices() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-model-demo", "-zedlink.appearance", "light"]
        app.launch()
        let model = app.buttons["model-picker"]
        XCTAssertTrue(model.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["choice-high"].exists)
        model.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Deep")
        XCTAssertTrue(app.buttons["choice-quick"].waitForNonExistence(timeout: 5))
        app.buttons["choice-deep"].tap()
        let high = app.buttons["choice-high"]
        XCTAssertTrue(high.waitForExistence(timeout: 5))
        high.tap()
        XCTAssertTrue(high.isSelected)
        capture("Model-and-reasoning-demo-light", in: app)
    }

    func testTerminalPreservesLiteralDraftWithoutSending() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-terminal-demo", "-zedlink.terminalStartFocused", "NO"]
        app.launch()
        let editor = app.textViews["terminal-draft"]
        XCTAssertTrue(editor.waitForExistence(timeout: 12))
        editor.tap()
        let command = "git log --oneline --author='Alex' --max-count=12"
        editor.typeText(command)
        XCTAssertEqual(editor.value as? String, command)
        XCTAssertGreaterThanOrEqual(editor.frame.height, 44)
        if app.keyboards.firstMatch.exists {
            let keyboard = app.keyboards.firstMatch.frame
            XCTAssertLessThanOrEqual(editor.frame.maxY, keyboard.minY + 1)
            XCTAssertLessThanOrEqual(app.buttons["run-terminal-draft"].frame.maxY, keyboard.minY + 1)
        }
        XCTAssertTrue(app.frame.contains(editor.frame))
        capture("Terminal-draft-demo", in: app)
        let focus = app.buttons["terminal-focus-toggle"]
        let close = app.buttons["close-terminal"]
        XCTAssertTrue(close.isHittable)
        focus.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(focus.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, command)
        if app.keyboards.firstMatch.exists {
            XCTAssertLessThanOrEqual(editor.frame.maxY, app.keyboards.firstMatch.frame.minY + 1)
        }
        capture("Terminal-focus-demo", in: app)
        focus.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, command)
        editor.typeText("\nnext")
        XCTAssertEqual(editor.value as? String, command + "\nnext")
        XCTAssertFalse(app.buttons["run-terminal-draft"].isEnabled)
        app.buttons["terminal-pad"].tap()
        XCTAssertTrue(app.staticTexts["Keys go directly to Zed"].waitForExistence(timeout: 5))
        let up = app.buttons["Up"]
        XCTAssertTrue(up.exists)
        XCTAssertFalse(up.isEnabled)
        app.buttons["close-terminal-pad"].tap()
        XCTAssertTrue(focus.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, command + "\nnext")
        app.buttons["clear-terminal-draft"].tap()
        XCTAssertTrue((editor.value as? String ?? "").isEmpty)
    }

    func testActivityAndBenchmarkTabs() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo"]
        app.launch()
        let tabs = app.tabBars.buttons
        XCTAssertTrue(tabs["Activity"].waitForExistence(timeout: 8))
        tabs["Activity"].tap()
        XCTAssertTrue(app.staticTexts["Unread"].waitForExistence(timeout: 5))
        capture("Activity-demo", in: app)
        XCTAssertGreaterThan(tabs["Benchmarks"].frame.midX, tabs["Activity"].frame.midX)
        tabs["Benchmarks"].tap()
        XCTAssertTrue(app.buttons["benchmark-setup"].waitForExistence(timeout: 5))
        capture("Benchmarks-demo", in: app)
        for _ in 0..<3 where !app.buttons["Review benchmark"].exists { app.swipeUp() }
        XCTAssertTrue(app.buttons["Review benchmark"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Review benchmark"].isEnabled)
    }

    func testBenchmarkPickerSwitchesFromExternalAgentToNativeModel() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo", "--zedlink-benchmark-demo"]
        app.launch()
        let tab = app.tabBars.buttons["Benchmarks"]
        XCTAssertTrue(tab.waitForExistence(timeout: 8))
        tab.tap()
        let picker = app.buttons["benchmark-setup"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        let sessions = app.segmentedControls.buttons["Sessions"]
        XCTAssertTrue(sessions.waitForExistence(timeout: 5))
        sessions.tap()
        let external = app.buttons["Update the project documentation"]
        XCTAssertTrue(external.waitForExistence(timeout: 5))
        external.tap()
        XCTAssertTrue(app.staticTexts["Codex"].waitForExistence(timeout: 5))
        picker.tap()
        let model = app.buttons["Brain 256K · Demo"]
        XCTAssertTrue(model.waitForExistence(timeout: 5))
        capture("Benchmark-models-demo", in: app)
        model.tap()
        let native = app.buttons["Local test project"]
        XCTAssertTrue(native.waitForExistence(timeout: 5))
        native.tap()
        let confirm = app.buttons["Use Brain 256K · Demo"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["demo · Zed Agent"].waitForExistence(timeout: 5))
        capture("Benchmark-native-demo", in: app)
        let review = app.buttons["Review benchmark"]
        for _ in 0..<3 where !review.exists { app.swipeUp() }
        XCTAssertTrue(review.exists)
        XCTAssertFalse(review.isEnabled)
    }

    func testConnectionOverviewAndDetails() {
        checkConnections(theme: "dark", largeText: false)
    }

    func testConnectionOverviewAndDetailsAtAccessibilitySize() {
        checkConnections(theme: "light", largeText: true)
    }

    func testCompletedConnectionCheckKeepsActiveWorkspaceVisible() {
        checkConnectionResult(passed: true)
    }

    func testFailedConnectionCheckAtAccessibilitySize() {
        checkConnectionResult(passed: false)
    }

    private func checkConnectionResult(passed: Bool) {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo", passed ? "--zedlink-check-passed" : "--zedlink-check-failed",
                               "-zedlink.appearance", passed ? "dark" : "light"]
        if !passed {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        }
        app.launch()
        let tab = app.tabBars.buttons["Connections"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        let check = app.buttons["check-connection"]
        XCTAssertTrue(check.waitForExistence(timeout: 5))
        XCTAssertTrue(check.label.contains("Check connection"))
        let result = (check.value as? String) ?? ""
        XCTAssertTrue(result.contains(passed ? "Passed" : "Failed"))
        XCTAssertGreaterThanOrEqual(check.frame.height, 44)
        XCTAssertLessThanOrEqual(check.frame.height, passed ? 88 : 210)
        XCTAssertLessThanOrEqual(check.frame.maxX, app.frame.maxX)
        let selected = app.buttons["switch-target-demo-workspace"]
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(selected.frame.minY, check.frame.maxY - 1)
        XCTAssertLessThan(selected.frame.minY, app.tabBars.firstMatch.frame.minY)
        if passed {
            let offline = app.buttons["switch-target-demo-offline"]
            XCTAssertTrue(offline.exists)
            XCTAssertGreaterThan(offline.frame.minY, selected.frame.minY)
        }
        capture(passed ? "Connections-passed-demo" : "Connections-failed-large-demo", in: app)
    }

    private func checkConnections(theme: String, largeText: Bool) {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo", "-zedlink.appearance", theme]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        }
        app.launch()
        let tab = app.tabBars.buttons["Connections"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'connection-details-'"))
        let row = rows.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(row.label.contains("Demo workstation"))
        XCTAssertTrue(row.label.contains("Live"))
        XCTAssertGreaterThanOrEqual(row.frame.height, 44)
        XCTAssertLessThanOrEqual(row.frame.maxX, app.frame.maxX)
        XCTAssertFalse(app.buttons["check-connection"].isEnabled)
        XCTAssertTrue(app.buttons["add-connection"].exists)
        capture("Connections-demo-\(theme)", in: app)

        row.tap()
        XCTAssertTrue(app.navigationBars["Connection details"].waitForExistence(timeout: 5))
        let elements = app.descendants(matching: .any)
        let title = elements["connection-name"].firstMatch
        let state = elements["connection-state"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(state.waitForExistence(timeout: 5))
        XCTAssertFalse(title.frame.intersects(state.frame))
        XCTAssertGreaterThan(state.frame.width, state.frame.height, "Status must stay on one line")
        XCTAssertLessThanOrEqual(state.frame.maxX, app.frame.maxX)
        XCTAssertTrue(app.staticTexts["https://demo.invalid"].exists)
        XCTAssertFalse(app.buttons["edit-connection"].isEnabled)
        capture("Connection-details-demo-\(theme)", in: app)

        let check = app.buttons["run-connection-check"]
        for _ in 0..<4 where !check.exists { app.swipeUp() }
        XCTAssertTrue(check.exists)
        XCTAssertFalse(check.isEnabled)
        XCTAssertTrue(elements["connection-step-sessions"].firstMatch.exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}

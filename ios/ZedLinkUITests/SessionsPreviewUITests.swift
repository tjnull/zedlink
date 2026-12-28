import XCTest
import UIKit

/// Isolated presentation fixture, never evidence of native agent integration.
final class SessionsPreviewUITests: XCTestCase {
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
        XCTAssertTrue(app.buttons["inbox-notice-" + String(repeating: "a", count: 64)].exists)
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
        app.tabBars.buttons["Sessions"].tap()
        XCTAssertTrue(app.navigationBars["Sessions"].waitForExistence(timeout: 5))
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

    private func capture(_ name: String, in app: XCUIApplication) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}

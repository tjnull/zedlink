import XCTest

/// Isolated presentation fixture, never evidence of native agent integration.
final class SessionsPreviewUITests: XCTestCase {
    func testInboxShowsPendingAndRecentAlertsAcrossProjects() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo"]
        app.launch()
        let inbox = app.buttons["session-inbox"]
        XCTAssertTrue(inbox.waitForExistence(timeout: 10))
        inbox.tap()
        XCTAssertTrue(app.navigationBars["Activity inbox"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Orbit API · Hermes Agent"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Orbit Notes · Claude Code"].firstMatch.exists)
        XCTAssertTrue(app.buttons["inbox-notice-" + String(repeating: "a", count: 64)].exists)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Activity-inbox-demo"
        image.lifetime = .keepAlways
        add(image)
        app.buttons["Done"].tap()
        XCTAssertTrue(inbox.waitForExistence(timeout: 5))
    }

    func testNewSessionUsesToolbarAndShowsWorkspace() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo", "-zedlink.appearance", "light"]
        app.launch()
        let create = app.navigationBars["Sessions"].buttons["new-session"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(identifier: "new-session").count, 1)
        let firstSession = app.staticTexts["Review deployment changes"]
        XCTAssertTrue(firstSession.exists)
        XCTAssertLessThan(firstSession.frame.midY, app.frame.maxY)
        create.tap()
        XCTAssertTrue(app.navigationBars["New Session"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["new-session-workspace"].exists)
        XCTAssertFalse(app.buttons["Create"].isEnabled)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(create.waitForExistence(timeout: 5))
    }

    func testWorkspaceSearchUsesProjectAndKeepsSessionIDsSeparate() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo"]
        app.launch()
        let active = app.buttons["thread-demo-review"]
        XCTAssertTrue(active.waitForExistence(timeout: 10))
        let search = app.searchFields.firstMatch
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
        app.buttons["session-filter-Running"].tap()
        XCTAssertTrue(app.staticTexts["Improve project navigation"].exists)
        XCTAssertFalse(app.staticTexts["Review deployment changes"].exists)
        app.buttons["pin-demo-nav"].tap()
        app.buttons["session-filter-Pinned"].tap()
        XCTAssertTrue(app.staticTexts["Improve project navigation"].exists)
        app.buttons["pin-demo-nav"].tap()
        XCTAssertTrue(app.staticTexts["No matching sessions"].exists)
        app.buttons["Show all sessions"].tap()
        XCTAssertTrue(app.staticTexts["Review deployment changes"].exists)
        XCTAssertTrue(app.staticTexts["Improve project navigation"].exists)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Sessions-demo-dark"; image.lifetime = .keepAlways; add(image)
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
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Model-and-reasoning-demo-light"
        image.lifetime = .keepAlways
        add(image)
    }
}

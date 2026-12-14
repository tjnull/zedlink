import XCTest

/// Isolated presentation fixture, never evidence of native agent integration.
final class SessionsPreviewUITests: XCTestCase {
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

import XCTest

final class OnboardingUITests: XCTestCase {
    func testLightThemeAndSystemTabs() {
        let app = XCUIApplication()
        app.launchArguments = ["-zedlink.appearance", "light"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Settings"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["Appearance"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Notifications"].exists || app.staticTexts["Notifications"].exists)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Light-settings-system-tabs"; image.lifetime = .keepAlways; add(image)
    }

    func testSessionsKeyboardDismissesWhenLeavingSearch() {
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(app.buttons["session-search"].waitForExistence(timeout: 10))
        app.buttons["session-search"].tap()
        let search = app.textFields["session-query"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("agent")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))

        // Submit through the focused field. Tapping the simulator's keyboard
        // button can trigger a failed accessibility scroll outside the app.
        XCTAssertTrue(app.keyboards.buttons["Search"].waitForExistence(timeout: 3))
        search.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "agent")

        app.tabBars.buttons["Connections"].tap()
        XCTAssertTrue(app.staticTexts["No connections"].waitForExistence(timeout: 5))
    }

    func testFirstUseReachesPairingControls() {
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(app.staticTexts["Choose a connection"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Connections"].tap()
        XCTAssertTrue(app.staticTexts["No connections"].waitForExistence(timeout: 5))
        app.buttons["add-connection"].tap()

        XCTAssertTrue(app.buttons["scan-pairing-qr"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Use pairing link from clipboard"].exists)
        XCTAssertTrue(app.textFields["gateway-endpoint"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["test-connection"].exists)
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "Pairing-fields"
        preview.lifetime = .keepAlways
        add(preview)
        app.buttons["Gateway identity"].tap()
        XCTAssertTrue(app.textFields["expected-gateway-id"].exists)
        for _ in 0..<4 {
            if app.buttons["pair-and-save"].exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(app.secureTextFields["pairing-code"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["pair-and-save"].exists)
    }
    /// Run only in an isolated simulator profile; never sends a pairing/network request.
    func testConnectionDraftSurvivesClosingAndChangingTabs() {
        let app = XCUIApplication()
        app.launchArguments = ["--zedlink-demo"]
        app.launch()
        app.tabBars.buttons["Connections"].tap()
        app.buttons["add-connection"].tap()
        let endpoint = app.textFields["gateway-endpoint"]
        XCTAssertTrue(endpoint.waitForExistence(timeout: 5))
        let address = "https://demo.invalid"
        endpoint.tap()
        // Check both fast text entry and repeated punctuation on the URL keyboard.
        endpoint.typeText("https")
        for character in "://" { endpoint.typeText(String(character)) }
        endpoint.typeText("demo.invalid")
        XCTAssertEqual(endpoint.value as? String, address)
        app.buttons["Close"].tap()
        XCTAssertTrue(endpoint.waitForNonExistence(timeout: 5))
        app.tabBars.buttons["Settings"].tap()
        app.tabBars.buttons["Connections"].tap()
        app.buttons["add-connection"].tap()
        XCTAssertTrue(endpoint.waitForExistence(timeout: 5))
        XCTAssertEqual(endpoint.value as? String, address)
    }

}

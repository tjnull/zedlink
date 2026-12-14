import XCTest
@testable import ZedLink

final class ModelSelectorTests: XCTestCase {
    func testAdvertisedSelectionsAndReadOnlyFallback() throws {
        let choice = ["id": "x", "name": "Deep", "group": "North", "description": "Code review"]
        var row: [String: Any] = ["id": "engine", "name": "Model", "category": "model",
                                  "editable": true, "current": "x", "choices": [choice]]
        let model = try XCTUnwrap(ModelSelector.parse(row, revision: "one"))
        XCTAssertEqual(model.selectedName, "Deep")
        XCTAssertTrue(model.editable)
        XCTAssertTrue(model.choices[0].matches("north"))
        XCTAssertTrue(model.choices[0].matches("review"))
        XCTAssertFalse(model.choices[0].matches("unknown"))
        XCTAssertFalse(try XCTUnwrap(ModelSelector.parse(row, revision: nil)).editable)
        row["editable"] = false
        XCTAssertFalse(try XCTUnwrap(ModelSelector.parse(row, revision: "one")).editable)
        row["category"] = "mode"
        XCTAssertNil(ModelSelector.parse(row, revision: "one"))
        row["category"] = "thought_level"
        row["choices"] = [choice, choice]
        XCTAssertNil(ModelSelector.parse(row, revision: "one"))
        XCTAssertTrue(NativeThreadSettings.parse(["configuration_owner": "external_agent"]).selectors.isEmpty)
    }

    func testNativeProviderIdentityAndThinking() {
        let settings = NativeThreadSettings.parse([
            "model": ["provider_id": "second", "id": "x"],
            "models": [["provider_id": "first", "id": "x", "name": "One"],
                       ["provider_id": "second", "id": "x", "name": "Two"]],
            "thinking_enabled": true, "selector_revision": "version",
            "selectors": [["id": "level", "name": "Reasoning", "category": "thought_level",
                           "current": "deep", "editable": true, "choices": [["id": "deep", "name": "High"]]]]
        ])
        XCTAssertEqual(settings.modelName, "Two")
        XCTAssertEqual(settings.effortName, "High")
        XCTAssertEqual(settings.selectors.count, 2)
    }
}

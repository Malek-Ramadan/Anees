import XCTest

final class VoicePadUITests: XCTestCase {
    private func actions() -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        let tab = app.buttons["Actions"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        XCTAssertTrue(app.buttons["actions.preview"].waitForExistence(timeout: 5))
        return app
    }

    func testSampleAnnotation() {
        let app = actions()
        app.buttons["actions.sample"].tap()
        app.buttons["actions.preview"].tap()
        let export = app.descendants(matching: .any).matching(identifier: "actions.export").firstMatch
        XCTAssertTrue(export.waitForExistence(timeout: 15), app.staticTexts["actions.notice"].firstMatch.label)
        app.buttons["actions.clear"].tap()
        let field = app.descendants(matching: .any).matching(identifier: "actions.prompt").firstMatch
        field.tap()
        field.typeText("Point out Save")
        app.buttons["actions.sample"].tap()
        app.buttons["actions.preview"].tap()
        XCTAssertTrue(export.waitForExistence(timeout: 15), app.staticTexts["actions.notice"].firstMatch.label)
        app.buttons["actions.clear"].tap()
        XCTAssertFalse(export.exists)
        XCTAssertFalse(app.buttons["actions.preview"].isEnabled)
    }

    func testReviewOnlyAndRejectInsecureLink() {
        let app = actions()
        let field = app.descendants(matching: .any).matching(identifier: "actions.prompt").firstMatch
        let preview = app.buttons["actions.preview"]
        field.tap()
        field.typeText("Copy Hello")
        XCTAssertFalse(app.buttons["actions.copy"].exists)
        preview.tap()
        XCTAssertTrue(app.buttons["actions.copy"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["actions.review"].label, "Hello")
        field.tap()
        field.typeText("x")
        XCTAssertFalse(app.buttons["actions.copy"].exists)
        app.buttons["actions.clear"].tap()
        field.tap()
        field.typeText("Open http://example.com")
        preview.tap()
        XCTAssertTrue(app.staticTexts["actions.notice"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["actions.notice"].label.contains("HTTPS"))
        XCTAssertFalse(app.buttons["actions.open"].exists)
    }

    func testPreviewAndEnd() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["Session preview · simulated answers"].waitForExistence(timeout: 10))
        app.buttons["voice.demo"].tap()
        XCTAssertTrue(app.buttons["voice.stop"].isEnabled)
        app.buttons["voice.stop"].tap()
        app.buttons["voice.end"].tap()
        XCTAssertTrue(app.buttons["New session"].exists)
    }
}

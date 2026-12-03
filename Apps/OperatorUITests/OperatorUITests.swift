import XCTest

final class OperatorUITests: XCTestCase {
  @MainActor func testFirstLaunchOpensPairingAndCanBeSkipped() throws {
    let app = XCUIApplication()
    app.launchEnvironment["TALLYCAM_TEST_RESET_WELCOME"] = "1"
    XCUIDevice.shared.orientation = .portrait
    app.launch()
    XCTAssertTrue(app.staticTexts["Welcome to TallyCam"].waitForExistence(timeout: 8))
    try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion])
    app.buttons["How to pair"].tap()
    XCTAssertTrue(app.staticTexts["Create an invitation"].exists)
    app.buttons["Next"].tap()
    XCTAssertTrue(app.staticTexts["Scan the pairing QR code"].exists)
    app.buttons["Next"].tap()
    app.buttons["Open pairing"].tap()
    XCTAssertTrue(app.textFields["Your name"].waitForExistence(timeout: 4))
    XCTAssertTrue(app.buttons["Find nearby Directors"].waitForExistence(timeout: 4))
    app.buttons["Done"].tap()
    app.buttons["Pair with Mac"].tap()
    XCTAssertTrue(app.buttons["Find nearby Directors"].waitForExistence(timeout: 4))
    app.buttons["Done"].tap()
    XCTAssertTrue(app.staticTexts["Welcome to TallyCam"].exists)
    app.buttons["Set up later"].tap()
    XCTAssertTrue(app.staticTexts["UNKNOWN"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.buttons["Pair"].exists)
    app.terminate()
    app.launchEnvironment.removeValue(forKey: "TALLYCAM_TEST_RESET_WELCOME")
    app.launch()
    XCTAssertTrue(app.staticTexts["UNKNOWN"].waitForExistence(timeout: 8))
    XCTAssertFalse(app.staticTexts["Welcome to TallyCam"].exists)
  }

  @MainActor func testOperatorAccessibilityLabelsAndHitRegions() throws {
    let app = XCUIApplication()
    XCUIDevice.shared.orientation = .portrait
    app.launch()
    if app.buttons["Set up later"].exists { app.buttons["Set up later"].tap() }
    XCTAssertTrue(app.staticTexts["UNKNOWN"].waitForExistence(timeout: 8))
    try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion])
    app.buttons["Pair"].tap()
    XCTAssertTrue(app.buttons["Find nearby Directors"].waitForExistence(timeout: 4))
    try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion])
  }

  @MainActor func testDisconnectedTallyAndPairingInBothOrientations() throws {
    let app = XCUIApplication()
    XCUIDevice.shared.orientation = .portrait
    defer { XCUIDevice.shared.orientation = .portrait }
    app.launch()
    if app.buttons["Set up later"].exists { app.buttons["Set up later"].tap() }
    XCTAssertTrue(app.staticTexts["UNKNOWN"].waitForExistence(timeout: 8))
    app.buttons["Full-screen tally"].tap()
    XCTAssertFalse(app.staticTexts["Camera Talkback"].exists)
    XCUIDevice.shared.orientation = .landscapeLeft
    XCTAssertTrue(app.staticTexts["UNKNOWN"].exists)
    app.buttons["Show talkback"].tap()
    XCTAssertTrue(app.staticTexts["Camera Talkback"].exists)
    app.buttons["Pair"].tap()
    XCTAssertTrue(app.buttons["Find nearby Directors"].waitForExistence(timeout: 4))
    XCUIDevice.shared.orientation = .portrait
    XCTAssertTrue(app.buttons["Pair with Director"].waitForExistence(timeout: 4))
    XCTAssertFalse(app.buttons["Pair with Director"].isEnabled)
    app.buttons["Done"].tap()
    XCTAssertTrue(app.staticTexts["UNKNOWN"].exists)
  }
}

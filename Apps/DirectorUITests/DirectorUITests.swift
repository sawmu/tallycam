import XCTest

final class DirectorUITests: XCTestCase {
  @MainActor func testCreateCameraAndRecoverItAfterLaunch() throws {
    let app = XCUIApplication()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    app.launchEnvironment["TALLYCAM_UI_TEST_DATABASE"] =
      directory.appendingPathComponent("session.sqlite").path
    app.launch()
    XCTAssertTrue(app.windows["TallyCam Director"].waitForExistence(timeout: 8))
    app.buttons["Add camera"].firstMatch.click()
    let name = app.textFields["Name"].firstMatch
    XCTAssertTrue(name.waitForExistence(timeout: 3))
    name.click()
    name.typeText("Studio left")
    app.buttons["Save"].click()
    XCTAssertTrue(app.staticTexts["Studio left"].waitForExistence(timeout: 4))
    app.terminate()
    app.launch()
    XCTAssertTrue(app.staticTexts["Studio left"].waitForExistence(timeout: 6))
    for title in [
      "Switcher Manager", "Camera Manager", "Message Centre", "Device Manager",
      "Network Diagnostics", "Session Management",
    ] {
      app.buttons[title].firstMatch.click()
      XCTAssertTrue(app.staticTexts[title].firstMatch.exists)
    }
    app.terminate()
  }
}

import XCTest

/// Uses the app the way a person would and keeps a picture of every screen.
final class ScreenTests: XCTestCase {
    let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        app.launch()
        let unlock = app.buttons["Unlock"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 60), "Grid OS did not start")
        shot("Lock Screen")
        unlock.tap()
        XCTAssertTrue(icon("Settings").waitForExistence(timeout: 10))
    }

    private func icon(_ name: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name)).firstMatch }
    /// A tappable row is one button, whose label starts with its title. Scrolls down to it if needed.
    private func tapRow(_ title: String) {
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        _ = row.waitForExistence(timeout: 5)
        for _ in 0..<8 where !(row.exists && row.isHittable) { app.swipeUp() }
        row.tap()
    }
    private func shot(_ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
    private func goHome() { app.descendants(matching: .any)["home-bar"].firstMatch.tap(); XCTAssertTrue(icon("Settings").waitForExistence(timeout: 5)) }

    func testEveryPreinstalledAppOpens() {
        shot("Home")
        for (name, sees) in [("Settings", "Appearance"), ("Files", "Documents"), ("GridStore", "Browse"), ("Clock", "World Clock"), ("Notes", "No notes"), ("Photos", "No photos yet"), ("Browser", "Bookmarks")] {
            icon(name).tap()
            XCTAssertTrue(app.staticTexts[sees].waitForExistence(timeout: 10) || app.buttons[sees].exists, "\(name) did not open")
            shot(name)
            goHome()
        }
    }

    func testDirectScriptWarnsFirst() {
        icon("Files").tap()
        tapRow("Scripts")
        tapRow("hello.mlx")
        app.buttons["Run"].tap()
        XCTAssertTrue(app.buttons["Don't run"].waitForExistence(timeout: 10))
        shot("Script warning")
        app.buttons["Run"].firstMatch.tap()
        app.buttons["Say hello"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Hello, world!"].waitForExistence(timeout: 5))
        shot("Popup")
    }

    func testDeveloperModeAddsTerminal() {
        icon("Settings").tap()
        tapRow("Developer")
        let toggle = app.switches.firstMatch
        toggle.tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(toggle.value as? String, "1", "the switch jumped back")
        shot("Developer Mode")
        goHome()
        XCTAssertTrue(icon("Terminal").waitForExistence(timeout: 10))
        icon("Terminal").tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Type help'")).firstMatch.waitForExistence(timeout: 10))
        // A new simulator covers the keyboard with a tip about sliding to type.
        let tip = app.buttons["Continue"]
        if tip.waitForExistence(timeout: 3) { tip.tap() }
        app.typeText("ps\n")
        let listed = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Home Screen'")).firstMatch.waitForExistence(timeout: 5)
        shot("Terminal")
        XCTAssertTrue(listed, "ps did not run. On screen: \(app.staticTexts.allElementsBoundByIndex.map(\.label)) typed: \(app.textFields.allElementsBoundByIndex.map { "\($0.value ?? "")" })")
        goHome()
        icon("Mellorix IDE").tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Copy AI prompt'")).firstMatch.waitForExistence(timeout: 10))
        shot("IDE")
        tapRow("hello.mlx")
        XCTAssertTrue(app.buttons["Build .mgapp"].waitForExistence(timeout: 10))
        shot("IDE editor")
        app.buttons["Build .mgapp"].tap()
        app.buttons["OK"].tap()
        XCTAssertTrue(app.staticTexts["hello 1.0.0 is built"].waitForExistence(timeout: 10))
        shot("IDE built")
    }
}

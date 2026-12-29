import XCTest

/// Uses the app the way a person would and keeps a picture of every screen.
final class ScreenTests: XCTestCase {
    let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        app.launch()
        // Grid OS always opens in the VM Manager.
        XCTAssertTrue(press("Start Mellors Grid OS").waitForExistence(timeout: 60), "The VM Manager did not appear")
    }
    private func press(_ name: String) -> XCUIElement { app.descendants(matching: .any)["press-" + name].firstMatch }
    private func start() {
        press("Start Mellors Grid OS").tap()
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
    private func goHome() { press("Home").tap(); XCTAssertTrue(icon("Settings").waitForExistence(timeout: 5)) }

    func testVMManager() {
        shot("VM Manager")
        app.buttons["New instance"].firstMatch.tap()
        XCTAssertTrue(app.buttons["From a distribution file"].waitForExistence(timeout: 5))
        shot("New instance choices")
        // The card behind the popup has the same words, so take the one that can be reached: the last.
        let same = app.buttons.matching(NSPredicate(format: "label == 'Default Grid OS'"))
        same.element(boundBy: same.count - 1).tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let tip = app.buttons["Continue"]
        if tip.waitForExistence(timeout: 2) { tip.tap() }
        shot("New instance name")
        app.buttons["OK"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Files'")).firstMatch.waitForExistence(timeout: 10))
        shot("Instance")
        tapRow("System"); Thread.sleep(forTimeInterval: 1); shot("System")
        tapRow("Navigation bar"); Thread.sleep(forTimeInterval: 1); shot("System part")
        tapRow("nav.mlx"); Thread.sleep(forTimeInterval: 1); shot("System code")
    }

    func testNavigationAndBrowser() {
        start()
        icon("Notes").tap()
        XCTAssertTrue(app.staticTexts["No notes"].waitForExistence(timeout: 10))
        goHome()
        icon("Clock").tap(); XCTAssertTrue(app.staticTexts["World Clock"].waitForExistence(timeout: 10) || app.buttons["World Clock"].exists)
        press("Open apps").tap(); Thread.sleep(forTimeInterval: 1); shot("Open apps")
        press("Back").tap(); Thread.sleep(forTimeInterval: 1)
        press("Back").tap(); XCTAssertTrue(icon("Settings").waitForExistence(timeout: 5))
        // Makes a web page in Files and opens it in the Browser.
        icon("Files").tap()
        tapRow("Documents")
        app.buttons["Add"].firstMatch.tap(); app.buttons["New web page"].firstMatch.tap(); app.buttons["OK"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 1); press("Back").tap(); Thread.sleep(forTimeInterval: 1)
        if !app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'index.html'")).firstMatch.exists { press("Back").tap(); Thread.sleep(forTimeInterval: 1) }
        tapRow("index.html"); app.buttons["Open in Browser"].firstMatch.tap()
        let hello = app.webViews.staticTexts["Hello"].waitForExistence(timeout: 20)
        shot("Page from disk")
        XCTAssertTrue(hello, "The page did not show")
    }

    func testEveryPreinstalledAppOpens() {
        start()
        shot("Home")
        for (name, sees) in [("Settings", "Appearance"), ("Files", "Documents"), ("GridStore", "Browse"), ("Clock", "World Clock"), ("Notes", "No notes"), ("Photos", "No photos yet"), ("Browser", "Bookmarks")] {
            icon(name).tap()
            XCTAssertTrue(app.staticTexts[sees].waitForExistence(timeout: 10) || app.buttons[sees].exists, "\(name) did not open")
            shot(name)
            goHome()
        }
    }

    func testDirectScriptWarnsFirst() {
        start()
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
        start()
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

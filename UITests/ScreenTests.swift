import XCTest
/// Preview branch only: installs new GridStore apps for real and takes pictures.
final class ScreenTests: XCTestCase {
    let app = XCUIApplication()
    override func setUp() {
        app.launch()
        let unlock = app.buttons["Unlock"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 60))
        unlock.tap()
        XCTAssertTrue(icon("GridStore").waitForExistence(timeout: 10))
    }
    func icon(_ n: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", n)).firstMatch }
    func begins(_ t: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", t)).firstMatch }
    func shot(_ n: String) { Thread.sleep(forTimeInterval: 0.9); let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a) }
    func home() { app.descendants(matching: .any)["home-bar"].firstMatch.tap(); _ = icon("GridStore").waitForExistence(timeout: 5) }
    func install(_ name: String) {
        icon("GridStore").tap()
        let f = app.textFields.firstMatch
        XCTAssertTrue(f.waitForExistence(timeout: 10)); f.tap()
        let tip = app.buttons["Continue"]; if tip.waitForExistence(timeout: 1.5) { tip.tap() }
        if let v = f.value as? String, !v.isEmpty { f.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 24)) }
        f.typeText(name)
        let get = app.buttons["Get"].firstMatch
        XCTAssertTrue(get.waitForExistence(timeout: 25), "\(name) not in store"); get.tap()
        let ok = app.buttons["Install"]; XCTAssertTrue(ok.waitForExistence(timeout: 25)); ok.tap()
        let open = app.buttons["Open"].firstMatch; XCTAssertTrue(open.waitForExistence(timeout: 15)); open.tap()
        let go = app.buttons["Open with these choices"]; if go.waitForExistence(timeout: 2.5) { go.tap() }
        Thread.sleep(forTimeInterval: 1)
    }
    func each(_ list: [(String, [String])]) { for (n, taps) in list { install(n); for t in taps { let b = begins(t); if b.waitForExistence(timeout: 3) { b.tap() } }; shot(n); home() } }
    func testGames() { each([("2048", []), ("Minesweeper", []), ("Blocks", ["Play"]), ("Breakout", ["Play"]), ("Memory Match", []), ("Tic Tac Toe", [])]) }
    func testTools() { each([("JSON Tool", []), ("API Client", []), ("Regex Tester", []), ("Encoder", []), ("Color Lab", []), ("Unit Converter", []), ("Password Maker", [])]) }
    func testLife() { each([("Tasks", []), ("Habits", []), ("Expenses", ["Add expense"]), ("Interval Timer", ["Start"]), ("Flashcards", ["Capitals", "Study"])]) }
    func testProfileMaker() {
        install("Profile Maker"); shot("Profile")
        begins("Start from a ready-made").tap(); app.buttons["School"].tap(); if app.buttons["Replace"].waitForExistence(timeout: 1.5) { app.buttons["Replace"].tap() }
        for _ in 0..<2 { app.swipeUp() }
        shot("Profile rules")
        for n in ["Features", "Apps", "Websites", "Settings"] { begins(n).tap(); shot("Profile " + n); app.buttons["Back"].tap(); Thread.sleep(forTimeInterval: 0.6); if !begins(n).isHittable { app.swipeUp() } }
        begins("Settings").tap(); begins("Home Screen").tap(); app.switches.element(boundBy: 0).tap(); shot("Profile lock"); app.buttons["Back"].tap(); Thread.sleep(forTimeInterval: 0.6); app.buttons["Back"].tap(); Thread.sleep(forTimeInterval: 0.6)
        for _ in 0..<2 { app.swipeUp() }
        begins("Review and export").tap(); shot("Profile export"); begins("Save JSON file").tap(); shot("Profile saved")
    }
}

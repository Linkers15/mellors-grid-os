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
        if !get.waitForExistence(timeout: 25) { shot("FAIL " + name); XCTFail("\(name): \(app.staticTexts.allElementsBoundByIndex.map(\.label)) field=\(f.value ?? "")"); return }; get.tap()
        let ok = app.buttons["Install"]; if !ok.waitForExistence(timeout: 25) { shot("FAIL " + name); XCTFail("\(name): \(app.staticTexts.allElementsBoundByIndex.map(\.label)) field=\(f.value ?? "")"); return }; ok.tap()
        let open = app.buttons["Open"].firstMatch; XCTAssertTrue(open.waitForExistence(timeout: 15)); open.tap()
        let go = app.buttons["Open with these choices"]; if go.waitForExistence(timeout: 2.5) { go.tap() }
        Thread.sleep(forTimeInterval: 1)
    }
    func each(_ list: [(String, [String])]) { for (n, taps) in list { install(n); for t in taps { let b = begins(t); if b.waitForExistence(timeout: 3) { b.tap() } }; shot(n); home() } }
    func tap(_ t: String, _ wait: Double = 6) { let b = begins(t); if b.waitForExistence(timeout: wait) { for _ in 0..<6 where !b.isHittable { app.swipeUp() }; b.tap() } else { shot("MISSING " + t); XCTFail("no \(t)") } }
    func make(_ name: String) {
        begins("New app").tap(); tap(name); let ok = app.buttons["OK"]; XCTAssertTrue(ok.waitForExistence(timeout: 5)); ok.tap(); Thread.sleep(forTimeInterval: 1)
    }
    func run(_ name: String) {
        app.buttons["Run"].firstMatch.tap(); let ok = app.buttons["Install"]; XCTAssertTrue(ok.waitForExistence(timeout: 15)); shot("Installing"); ok.tap()
        let go = app.buttons["Open with these choices"]; if go.waitForExistence(timeout: 3) { go.tap() }; Thread.sleep(forTimeInterval: 1); shot("Built " + name)
    }
    func testBuilder() {
        install("App Builder"); shot("Builder home"); make("Shopping list"); shot("Project"); app.swipeUp(); shot("Project 2"); app.swipeDown(); app.swipeDown()
        tap("Shopping list screen", 2); if !begins("Add part").exists { app.swipeUp() }
        shot("After screen"); run("Shopping list"); home()
    }
    func testBuilderEditing() {
        install("App Builder"); make("Counter")
        tap("Counter"); shot("Screen editor"); tap("Button"); shot("Part"); tap("When tapped"); shot("Steps"); tap("Add step"); shot("Add step"); tap("If"); shot("If added")
        tap("By", 3); shot("Value"); tap("Tool"); shot("Tools")
    }
    func testBuilderGame() { install("App Builder"); make("Catching game"); run("Catch"); tap("Play"); Thread.sleep(forTimeInterval: 0.5); shot("Game on"); home() }
    func testApps() { each([("QR Maker", []), ("Sudoku", []), ("Word Guess", ["Q", "W"]), ("Text Compare", ["Compare"]), ("Days Until", ["New day"]), ("Loan Calculator", [])]) }
    func testTasks() {
        install("Tasks"); let f = app.textFields.firstMatch; f.tap(); let tip = app.buttons["Continue"]; if tip.waitForExistence(timeout: 1.5) { tip.tap() }
        f.typeText("Call Sam\n"); Thread.sleep(forTimeInterval: 1); tap("Call Sam"); shot("Task"); tap("1 min", 3); shot("Task reminder"); app.swipeUp(); shot("Task lower")
    }
}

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
    func at(_ x: Double, _ y: Double) { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap(); Thread.sleep(forTimeInterval: 1) }
    func testBuilderEditing() {
        install("App Builder"); make("Counter")
shot("Project"); at(0.4, 0.305); Thread.sleep(forTimeInterval: 1); shot("Screen editor")
        at(0.4, 0.62); shot("Part"); tap("When tapped", 3); shot("Steps"); tap("Add step"); shot("Add step"); tap("If"); app.swipeUp(); shot("If added"); app.swipeDown()
        tap("By"); shot("Value"); app.swipeUp(); shot("Value lower"); tap("Tool"); shot("Tools"); home()
        icon("App Builder").tap(); Thread.sleep(forTimeInterval: 1)
        for _ in 0..<8 where !begins("New app").exists { let b = app.buttons["Back"].firstMatch; if b.exists { b.tap() }; Thread.sleep(forTimeInterval: 0.6) }
        shot("Back home"); begins("New app").tap(); tap("Catching game"); app.buttons["OK"].tap(); Thread.sleep(forTimeInterval: 1)
        run("Catch"); tap("Play"); Thread.sleep(forTimeInterval: 0.3); shot("Game on")
    }
}

import XCTest

/// The app on a simulated iPhone or iPad, with the live pages. Every test leaves pictures: the workflow hands them over as "onesixty-pictures".
/// A simulator has no microphone, no vibration and no real App Store iPhone around it: those need a hand.
@MainActor
class AppTest: XCTestCase {
    static let site = "https://onesixty-prep.vercel.app"
    var app = XCUIApplication()

    override func setUp() async throws { continueAfterFailure = false }

    /// What the screen showed when something was not as expected.
    override func record(_ issue: XCTIssue) {
        picture("failed")
        super.record(issue)
    }

    /// `seed` is what the page has saved; an empty one is a newcomer, nil leaves everything as it was.
    func open(_ path: String = "/app", language: String = "en", seed: [String: Any]? = [:], voice: Bool = false) {
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "ar" ? "ar_MA" : language == "fr" ? "fr_FR" : "en_US"]
        app.launchEnvironment["ONESIXTY_START"] = path.hasPrefix("http") ? path : Self.site + path
        if let seed { app.launchEnvironment["ONESIXTY_SEED"] = seed.isEmpty ? "" : String(data: try! JSONSerialization.data(withJSONObject: seed), encoding: .utf8)! }
        if voice { app.launchEnvironment["ONESIXTY_VOICE"] = "1" }
        app.launch()
        // The page is often there before the launch picture has gone, and the picture takes every tap.
        _ = gone(app.descendants(matching: .any)["cover"].firstMatch, 60)
    }

    static func known(_ more: [String: Any] = [:]) -> [String: Any] {
        let today = Int(Date().timeIntervalSince1970 / 86_400)
        let base: [String: Any] = ["v": 1, "onboarded": true, "placed": true, "log": [["d": today - 1, "s": 600, "n": 9]], "streak": ["run": 1, "best": 1, "days": 1]]
        return base.merging(more) { $1 }
    }

    /// Anything on the screen that says this.
    func text(_ words: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch }
    func button(_ name: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch }

    @discardableResult
    func see(_ element: XCUIElement, _ seconds: TimeInterval = 50, _ line: UInt = #line) -> XCUIElement {
        XCTAssertTrue(element.waitForExistence(timeout: seconds), "not on the screen", line: line)
        return element
    }

    /// Waits until it is no longer there.
    func gone(_ element: XCUIElement, _ seconds: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while element.exists {
            if Date() > end { return false }
            rest(0.2)
        }
        return true
    }

    func press(_ name: String, _ line: UInt = #line) { see(button(name), 50, line).tap() }

    /// The iPhone's own question, for example for the microphone.
    func allow(_ line: UInt = #line) {
        XCTAssertTrue(yes.waitForExistence(timeout: 20), "the iPhone did not ask", line: line)
        picture("asks")
        yes.tap()
    }

    var yes: XCUIElement { XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"].firstMatch }

    /// A line for whoever reads the results.
    func note(_ name: String, _ words: String) {
        let line = "NOTE \(name): \(words)"
        print(line)
        let paper = XCTAttachment(string: line)
        paper.name = "note"
        paper.lifetime = .keepAlways
        add(paper)
    }

    func picture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "\(String(describing: type(of: self)))-\(self.name.split(separator: " ").last?.dropLast() ?? "")-\(name)"
        shot.lifetime = .keepAlways
        add(shot)
    }
    func rest(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }
}

final class Online: AppTest {
    func testNewcomer() {
        open()
        see(text("Find out where you stand"))
        rest(1)
        picture("today")
        press("Start")
        see(text("Real or invented?"))
        rest(0.6)
        picture("check")
        XCUIDevice.shared.press(.home)
        rest(2)
        picture("icon")
    }

    func testFrench() { open(language: "fr"); see(app.webViews.firstMatch); see(button("Commencer")); rest(1); picture("today") }
    func testArabic() { open(language: "ar"); see(app.webViews.firstMatch); see(button("ابدأ").exists ? button("ابدأ") : app.webViews.buttons.firstMatch); rest(1); picture("today") }

    /// The progress was only in the app's own copy, so the page can have it from there alone.
    func testProgressComesBack() {
        open(seed: Self.known(["profile": ["target": 135, "exam": NSNull(), "plan": "standard", "lang": "en"]]))
        see(text("Goal 135"))
        XCTAssertFalse(text("Find out where you stand").exists, "the app forgot the learner")
        rest(1)
        picture("today")
    }

    func testSpeaking() {
        open("/app/practice/speak-photo", seed: Self.known(), voice: true)
        press("Allow the microphone")
        allow()
        press("Yes, show my words")
        if yes.waitForExistence(timeout: 4) { picture("asks-for-words"); yes.tap() }
        press("Start now")
        see(button("Finish"))
        rest(9)
        picture("speaking")
        press("Finish")
        see(text("The app heard"), 40)
        // On a slow machine the picture comes seconds after the page.
        rest(3)
        picture("result")
        XCTAssertTrue(text("two people who are working outside").exists, "the words are not there")
        see(text("Read a model answer"), 40)
        picture("marked")
        // A button that stays pressed is no plain button for the test.
        let you = see(app.descendants(matching: .any).matching(NSPredicate(format: "label == 'You'")).firstMatch)
        let before = "\(you.elementType.rawValue) \(you.value ?? "-")"
        you.tap()
        rest(3)
        picture("playing")
        note("playing", "before: \(before), after: \(you.elementType.rawValue) \(you.value ?? "-")")
    }

    func testReminderAndSettings() {
        open("/app/settings", seed: Self.known())
        see(text("Use it without internet"), 40)
        XCTAssertTrue(text("1.0.0 (1)").exists, "the page does not know which app it is in")
        press("Set a time")
        rest(0.8)
        picture("sheet")
        let remind = see(button("Remind me"))
        let place = remind.frame
        remind.tap()
        if !yes.waitForExistence(timeout: 20) {
            note("reminder", "no question after a tap at \(place); the button is at \(remind.frame)")
            picture("no-question")
            // As a finger does it: on the place, not on the name.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.86)).tap()
        }
        allow()
        see(text("Done. See you at"))
        rest(0.5)
        picture("done")
        // Every first tap has to count, soon after the sheet has come and later.
        for pause in [0.4, 0.8, 1.5, 3] {
            open("/app/settings", seed: Self.known())
            press("Set a time")
            rest(pause)
            let again = see(button("Remind me"))
            let place = again.frame
            again.tap()
            note("reminder after \(pause) s", "done: \(text("Done. See you at").waitForExistence(timeout: 10)), tap at \(place), button at \(again.frame)")
        }
    }

    func testKeyboard() {
        open("/app/practice/fill-blanks", seed: Self.known())
        let field = see(app.textFields.firstMatch, 50)
        rest(2)
        field.tap()
        let drawn = app.keyboards.firstMatch.waitForExistence(timeout: 20)
        rest(2)
        picture("keyboard")
        // Without a keyboard on the screen the letters still arrive, if the field is really open.
        field.typeText("tory")
        rest(3)
        picture("typed")
        note("keyboard", "drawn: \(drawn) at \(drawn ? "\(app.keyboards.firstMatch.frame)" : "-"), the field says \(field.value ?? "-")")
        guard !drawn else { return }
        // Is it this Mac, which lends its own keyboard to the device? Then a field of iOS itself has none either.
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        rest(3)
        settings.swipeDown()
        let search = settings.searchFields.firstMatch
        if search.waitForExistence(timeout: 20) { search.tap() }
        let theirs = settings.keyboards.firstMatch.waitForExistence(timeout: 15)
        rest(1)
        picture("settings")
        note("keyboard", "ours: \(drawn), in the settings of iOS: \(theirs)")
        XCTAssertFalse(theirs, "no keyboard")
    }

    func testNoConnectionAtAll() {
        for (language, word) in [("en", "No connection"), ("fr", "Pas de connexion"), ("ar", "لا يوجد اتصال")] {
            open("https://onesixty-prep.vercel.app:444/app", language: language)
            see(text(word), 70)
            rest(0.4)
            picture(language)
        }
    }
}

/// Does every tap count? The same page in our app and in Safari, a sheet that opens and closes.
final class Taps: AppTest {
    private func count(_ rounds: Int, _ pause: Double) -> [String] {
        var lost: [String] = []
        let title = text("Same time tomorrow?")
        let open = see(button("Set a time"), 60)
        for round in 1...rounds {
            rest(pause)
            open.tap()
            if !title.waitForExistence(timeout: 6) { lost.append("open \(round)"); picture("lost-open-\(round)"); continue }
            rest(pause)
            button("Close").tap()
            if !gone(title, 6) { lost.append("close \(round)"); picture("lost-close-\(round)"); button("Close").tap(); _ = gone(title, 6) }
        }
        return lost
    }

    func testApp() {
        open("/app/settings", seed: Self.known())
        let quick = count(5, 0.3)
        let calm = count(5, 1.5)
        note("taps in the app", "20 taps, lost after 0.3 s: \(quick), lost after 1.5 s: \(calm)")
    }

    func testSafari() {
        app = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        app.launch()
        XCUIDevice.shared.system.open(URL(string: Self.site + "/app/settings")!)
        // Safari greets a new device with a word or two.
        for word in ["Continue", "Not Now", "Close"] where button(word).waitForExistence(timeout: 3) { button(word).tap() }
        rest(3)
        picture("start")
        let quick = count(5, 0.3)
        let calm = count(5, 1.5)
        note("taps in Safari", "20 taps, lost after 0.3 s: \(quick), lost after 1.5 s: \(calm)")
    }
}

/// Pictures of everything a learner meets, to look at.
final class Tour: AppTest {
    func testTour() {
        for path in ["learn", "mock", "progress", "settings", "words", "plan", "practice/read-select", "practice/write-photo", "practice/listen-type", "practice/interactive-reading", "practice/interactive-listening", "lesson/ls-fill-blanks-1", "game/sprint", "start"] {
            open("/app/" + path, seed: Self.known())
            see(app.webViews.firstMatch)
            rest(5)
            picture(path.replacingOccurrences(of: "/", with: "-"))
        }
        for path in ["duel", "guess", "about"] {
            open("/" + path, seed: Self.known())
            see(app.webViews.firstMatch)
            rest(5)
            picture("site-" + path)
        }
    }
}

/// Gives the pages the time to put themselves on the device.
final class Keeping: AppTest {
    func testKeepsItself() {
        open(seed: Self.known())
        see(button("Start, 15 minutes"), 90)
        rest(40)
    }
}

/// The workflow makes the device dark first.
final class Night: AppTest {
    func testNight() {
        open(seed: Self.known())
        see(button("Start, 15 minutes"))
        rest(1)
        picture("today")
        open("/app/exam?kind=half", seed: Self.known())
        see(text("Three checks"))
        rest(1)
        picture("mock-is-white")
    }
}

/// The workflow takes the site away from the machine first (/etc/hosts). What was opened before must open again.
final class Offline: AppTest {
    func testOpensWithoutInternet() {
        open(seed: nil)
        see(text("Today"), 50)
        rest(3)
        picture("today")
        open("/app/practice/fill-blanks", seed: nil)
        see(app.textFields.firstMatch, 50)
        rest(4)
        picture("task")
    }
}

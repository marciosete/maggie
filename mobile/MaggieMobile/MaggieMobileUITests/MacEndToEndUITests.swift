import XCTest

/// Drives the app against a real Maggie on a Mac (Maggie Dev for development): pairs,
/// waits for the live sidebar, and starts a session in a folder. Skipped unless run with
///
///   TEST_RUNNER_MAGGIE_PAIRING_LINK='maggie://pair?…'   (from the Mac's Settings › Mobile)
///   TEST_RUNNER_MAGGIE_FOLDER='<folder name>'           (a folder with a git checkout)
///
/// in xcodebuild's environment. A device paired before skips the pairing.
final class MacEndToEndUITests: XCTestCase {
    func testPairSeeTheSidebarAndStartASession() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let link = environment["MAGGIE_PAIRING_LINK"], let folder = environment["MAGGIE_FOLDER"] else {
            throw XCTSkip("Set TEST_RUNNER_MAGGIE_PAIRING_LINK and TEST_RUNNER_MAGGIE_FOLDER to run against a Mac.")
        }

        let app = launchConnected(link: link)
        attach("sidebar", app)

        // New Session in the folder; the new session opens.
        app.buttons["new-session"].firstMatch.tap()
        let folderButton = app.buttons["folder-\(folder)"]
        XCTAssertTrue(folderButton.waitForExistence(timeout: 10), "no folder named \(folder)")
        XCTAssertTrue(folderButton.isEnabled, "\(folder) can't take a session")
        folderButton.tap()
        XCTAssertTrue(app.buttons["Close Session"].waitForExistence(timeout: 20), "the new session didn't open")
        attach("new session", app)
    }

    /// Opens a shell session the Mac titled TEST_RUNNER_MAGGIE_SESSION, sees its screen,
    /// and answers it from the keyboard's accessory bar: the "y" reply runs `y` in the
    /// shell, which says it has no such command. (Needs the software keyboard, so turn
    /// off the Simulator's hardware keyboard.) With TEST_RUNNER_MAGGIE_HOLD it then stays
    /// that many seconds, for the Mac's side to be driven meanwhile.
    func testTheTerminalMirrorsAShell() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let title = environment["MAGGIE_SESSION"] else {
            throw XCTSkip("Set TEST_RUNNER_MAGGIE_SESSION to the title of a shell session on the Mac.")
        }

        let app = launchConnected(link: environment["MAGGIE_PAIRING_LINK"])

        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no session titled \(title)")
        row.tap()

        let terminal = app.descendants(matching: .any)["terminal-view"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        // The Mac's screen arrives: a shell prompt.
        wait(for: terminal) { $0.contains("%") || $0.contains("$") }
        attach("opened", app)

        terminal.tap()
        let reply = app.buttons["Reply y"]
        XCTAssertTrue(reply.waitForExistence(timeout: 10), "no accessory bar; is the hardware keyboard on?")
        reply.tap()
        wait(for: terminal, toShow: "not found: y")
        attach("replied", app)

        if let hold = environment["MAGGIE_HOLD"].flatMap(Double.init) {
            Thread.sleep(forTimeInterval: hold)
            attach("after hold", app)
        }
    }

    /// Types over a link slowed to TEST_RUNNER_MAGGIE_LATENCY seconds each way back from
    /// the Mac: once the session has echoed, typed characters show before the echo, and
    /// once the echo is in they show once, with no guesses left over.
    func testTypingFeelsLocalOnASlowLink() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let title = environment["MAGGIE_SESSION"], let latency = environment["MAGGIE_LATENCY"].flatMap(Double.init) else {
            throw XCTSkip("Set TEST_RUNNER_MAGGIE_SESSION and TEST_RUNNER_MAGGIE_LATENCY.")
        }
        let app = launchConnected(link: environment["MAGGIE_PAIRING_LINK"], environment: ["MAGGIE_SIMULATED_LATENCY": String(latency)])
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10 + latency * 2))
        row.tap()
        let terminal = app.descendants(matching: .any)["terminal-view"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        wait(for: terminal) { $0.contains("%") || $0.contains("$") }
        terminal.tap()

        // Let a few pings measure the slow link, then type one character and wait for
        // its echo, which earns the session's trust.
        Thread.sleep(forTimeInterval: latency * 4)
        let marker = "q\(Int.random(in: 100...999))"
        app.keys[String(marker.first!)].tap()
        wait(for: terminal) { $0.contains(String(marker.first!)) }

        // The rest shows at once, though the Mac's echo is still on its way.
        for character in marker.dropFirst() {
            app.keys[String(character)].tap()
        }
        attach("predicted", app)
        XCTAssertFalse((terminal.value as? String ?? "").contains(marker), "the echo came faster than the simulated link")

        // The echo arrives; the guesses give way to it.
        wait(for: terminal) { $0.contains(marker) }
        Thread.sleep(forTimeInterval: 0.5)
        attach("echoed", app)
        for _ in marker { app.keys["delete"].tap() }
        wait(for: terminal) { !$0.contains(marker) }
    }

    /// Holding the on-screen keyboard's delete key keeps deleting: a word typed into the
    /// shell session TEST_RUNNER_MAGGIE_SESSION goes whole, not one character of it.
    func testHoldingDeleteKeepsDeleting() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let title = environment["MAGGIE_SESSION"] else {
            throw XCTSkip("Set TEST_RUNNER_MAGGIE_SESSION to the title of a shell session on the Mac.")
        }
        let app = launchConnected(link: environment["MAGGIE_PAIRING_LINK"])
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no session titled \(title)")
        row.tap()
        let terminal = app.descendants(matching: .any)["terminal-view"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        wait(for: terminal) { $0.contains("%") || $0.contains("$") }
        terminal.tap()

        let word = "zq" + String((0..<10).map { _ in "abcdefghijklmnoprstuvwy".randomElement()! })
        for character in word {
            app.keys[String(character)].tap()
        }
        wait(for: terminal, toShow: word)
        attach("typed", app)

        app.keys["delete"].press(forDuration: 3)
        wait(for: terminal) { !$0.contains("zq") }
        attach("deleted", app)
    }

    /// Walks through the board, the usage sheet and a session's preview, screenshotting
    /// each, on whichever device class it runs.
    func testBoardUsageAndPreview() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let title = environment["MAGGIE_SESSION"] else {
            throw XCTSkip("Set TEST_RUNNER_MAGGIE_SESSION.")
        }
        let app = launchConnected(link: environment["MAGGIE_PAIRING_LINK"])

        app.buttons["Board"].tap()
        XCTAssertTrue(app.navigationBars["Board"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2)
        attach("board", app)
        app.buttons["Done"].tap()

        app.buttons["Usage"].tap()
        XCTAssertTrue(app.navigationBars["Usage"].waitForExistence(timeout: 10))
        let cost = app.staticTexts["Cost"].firstMatch
        _ = cost.waitForExistence(timeout: 70)
        attach("usage", app)
        app.buttons["Done"].tap()

        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Rename…"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2)
        attach("preview", app)
    }

    /// Takes the microphone on this device, hears Maggie's greeting as a caption, mutes,
    /// and hangs up. Needs TEST_RUNNER_MAGGIE_VOICE=1 and a Mac with an OpenAI key; the
    /// simulator's microphone must be allowed first (`simctl privacy … grant microphone`),
    /// or the permission alert is answered when it shows. With TEST_RUNNER_MAGGIE_HOLD it
    /// keeps the line open that many seconds before hanging up, to be talked to.
    func testTalkingFromTheDevice() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MAGGIE_VOICE"] == "1" else {
            throw XCTSkip("Set TEST_RUNNER_MAGGIE_VOICE=1 to talk to a Mac.")
        }
        addUIInterruptionMonitor(withDescription: "microphone") { alert in
            let allow = alert.buttons["Allow"]
            guard allow.exists else { return false }
            allow.tap()
            return true
        }
        let app = launchConnected(link: environment["MAGGIE_PAIRING_LINK"])

        let voice = app.buttons["voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 10), "no Voice button: does the Mac offer the voice?")
        voice.tap()
        XCTAssertTrue(app.navigationBars["Voice"].waitForExistence(timeout: 10))
        let status = app.staticTexts["voice-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        attach("voice sheet", app)

        let talk = app.buttons["voice-talk-here"]
        XCTAssertTrue(talk.waitForExistence(timeout: 10))
        talk.tap()
        app.tap() // lets the interruption monitor see a permission alert, if one shows
        let mute = app.buttons["voice-mute"]
        XCTAssertTrue(mute.waitForExistence(timeout: 40), "this device didn't become the handset: \(status.label)")
        expectation(for: NSPredicate(format: "label IN %@", ["Listening", "Speaking", "Hearing you…"]), evaluatedWith: status)
        waitForExpectations(timeout: 40)
        attach("talking", app)

        // The greeting comes back as a caption.
        let greeting = app.staticTexts["Maggie"].firstMatch
        XCTAssertTrue(greeting.waitForExistence(timeout: 40), "no caption from Maggie: \(status.label)")
        attach("greeted", app)

        if let hold = environment["MAGGIE_HOLD"].flatMap(Double.init) {
            Thread.sleep(forTimeInterval: hold)
            attach("after hold", app)
        }

        mute.tap()
        expectation(for: NSPredicate(format: "label == 'Muted'"), evaluatedWith: status)
        waitForExpectations(timeout: 10)
        attach("muted", app)

        app.buttons["voice-hang-up"].tap()
        expectation(for: NSPredicate(format: "label == 'Voice is off'"), evaluatedWith: status)
        waitForExpectations(timeout: 20)
        attach("hung up", app)
    }

    /// Launches the app and waits until it is connected, pairing first with `link` if
    /// this simulator isn't paired. (Typing the link on the simulator's keyboard can drop
    /// characters, so it is opened as tapping it would.)
    private func launchConnected(link: String?, environment: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = environment
        app.launch()
        if app.buttons["Pair a Mac"].waitForExistence(timeout: 5) {
            guard let link, let url = URL(string: link) else {
                XCTFail("not paired; set TEST_RUNNER_MAGGIE_PAIRING_LINK")
                return app
            }
            app.open(url)
            let pair = app.buttons["pair"]
            XCTAssertTrue(pair.waitForExistence(timeout: 10))
            pair.tap()
        }
        let state = app.staticTexts["connection-state"]
        XCTAssertTrue(state.waitForExistence(timeout: 20))
        expectation(for: NSPredicate(format: "label BEGINSWITH 'Connected to'"), evaluatedWith: state)
        waitForExpectations(timeout: 20)
        return app
    }

    /// Waits until the terminal's text has `text`.
    private func wait(for terminal: XCUIElement, toShow text: String) {
        wait(for: terminal) { $0.contains(text) }
    }

    private func wait(for terminal: XCUIElement, until condition: @escaping (String) -> Bool) {
        let predicate = NSPredicate { element, _ in
            guard let value = (element as? XCUIElement)?.value as? String else { return false }
            return condition(value)
        }
        expectation(for: predicate, evaluatedWith: terminal)
        waitForExpectations(timeout: 15)
    }

    private func attach(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

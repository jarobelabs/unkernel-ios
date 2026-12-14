// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

/// Copy and paste in the terminal (JAR-321), in the DEBUG terminal-only mode
/// (-UKForceTerminal: typed and pasted text echoes locally, no kernel).
final class ClipboardTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-UKForceTerminal", "YES", "-UKShowKeyboardBar", "YES"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let launched: XCUIApplication = app
        MainActor.assumeIsolated { launched.chooseDistroIfNeeded() }
    }

    override func tearDownWithError() throws {
        XCUIDevice.shared.orientation = .portrait
        app.terminate()
    }

    /// The bar's paste control delivers the pasteboard text with its `#` intact
    /// (a Claude Code login code looks like `code#state`).
    func testBarPasteKeepsHash() throws {
        let terminal = app.webViews.firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 20), "terminal web view")
        terminal.tap()

        UIPasteboard.general.string = "abc#def"
        let paste = app.descendants(matching: .any)["key-paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 10), "paste control")
        paste.tap()

        // xterm's rows are not in the accessibility tree, and reading the
        // pasteboard here would block on the runner's own paste prompt, so the
        // DEBUG build reports what reached VMController.pasteText on the bar.
        let bar = app.otherElements["keyboard-bar"]
        var value = ""
        for _ in 0..<20 where value != "pasted: abc#def" {
            Thread.sleep(forTimeInterval: 0.25)
            value = bar.value as? String ?? ""
        }
        XCTAssertEqual(value, "pasted: abc#def", "paste control delivered the text, # included")
        // No "Allow Paste" alert in the app.
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// The Select toggle and Copy key exist, and rotating while selection mode
    /// is on (and after a long press on the terminal) does not crash.
    func testRotateInSelectionMode() throws {
        let terminal = app.webViews.firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 20), "terminal web view")
        terminal.tap()

        let select = app.buttons["key-select"]
        XCTAssertTrue(select.waitForExistence(timeout: 10), "select toggle")
        XCTAssertTrue(app.buttons["key-copy"].exists, "copy key")
        select.tap()
        XCTAssertEqual(select.value as? String, "On")

        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        var orientations: [UIDeviceOrientation] = [.landscapeLeft, .portrait, .landscapeRight, .portrait]
        if isPad { orientations.insert(.portraitUpsideDown, at: 2) }
        for orientation in orientations {
            terminal.press(forDuration: 0.8)
            XCUIDevice.shared.orientation = orientation
            XCTAssertEqual(app.state, .runningForeground, "\(orientation.rawValue)")
        }

        select.tap()
        XCTAssertEqual(select.value as? String, "Off")
        XCTAssertEqual(app.state, .runningForeground)
    }
}

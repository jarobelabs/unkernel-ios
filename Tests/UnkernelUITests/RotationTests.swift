// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

/// Regression test for the TestFlight build 8 crash (iOS 27.3, "Turned
/// sideways"): UIKit aborted in -[UIGestureRecognizer _delayTouch:forEvent:]
/// with a nil touch while the terminal and keyboard bar were up. Rotates
/// through every orientation with the keyboard up, tapping and holding bar
/// keys around each rotation, and checks the app is still alive.
///
/// The DEBUG-only -UKForceTerminal shows the terminal without booting a
/// kernel, so the test stays fast and deterministic on the iOS 27 simulator
/// (and still runs if its WebKit ever lacks JSPI); -UKShowKeyboardBar keeps
/// the bar on screen even when the simulator uses a hardware keyboard.
final class RotationTests: XCTestCase {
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

    func testRotateWithKeyboardUpWhileUsingTheBar() throws {
        let terminal = app.webViews.firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 20), "terminal web view")
        terminal.tap()

        let up = app.buttons["key-↑"]
        let esc = app.buttons["key-esc"]
        XCTAssertTrue(up.waitForExistence(timeout: 10), "keyboard bar")

        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        var orientations: [UIDeviceOrientation] = [.landscapeLeft, .portrait, .landscapeRight, .portrait]
        if isPad { orientations.insert(.portraitUpsideDown, at: 2) }

        for round in 0..<3 {
            for orientation in orientations {
                // A held, repeating arrow key across the rotation.
                up.press(forDuration: 0.6)
                XCUIDevice.shared.orientation = orientation
                esc.tap()
                app.buttons["key-ctrl"].tap()
                app.buttons["key-|"].tap()
                XCTAssertEqual(app.state, .runningForeground, "round \(round), \(orientation.rawValue)")
            }
        }
        // Still interactive after all that.
        terminal.tap()
        XCTAssertTrue(app.buttons["key-tab"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
    }
}

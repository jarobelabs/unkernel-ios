// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

/// The first-launch distro chooser (JAR-318). The DEBUG-only -UKCatalog gives
/// each run its own empty machine catalog, so it starts as a fresh install.
///
/// On iOS 27 (CI) the chosen distro really boots; older simulators have no
/// JSPI, so they use -UKForceTerminal.
final class FirstLaunchTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testChosenDistroBootsAndSurvivesRelaunch() {
        let app = XCUIApplication()
        app.launchArguments += ["-UKCatalog", UUID().uuidString]
        if #unavailable(iOS 27) { app.launchArguments += ["-UKForceTerminal", "YES"] }
        app.launch()
        defer { app.terminate() }

        let chooser = app.descendants(matching: .any)["distro-chooser"]
        XCTAssertTrue(chooser.waitForExistence(timeout: 20), "chooser on first launch")
        XCTAssertTrue(chooser.buttons["distro-debian"].exists)
        XCTAssertFalse(app.webViews.firstMatch.exists, "nothing boots before the choice")
        chooser.buttons["distro-alpine"].tap()
        assertBooted(app)

        app.terminate()
        app.launch()
        assertBooted(app)
        XCTAssertFalse(chooser.exists, "no chooser after the choice")
        app.buttons["Machines"].tap()
        let machine = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Alpine 3.24'")).firstMatch
        XCTAssertTrue(machine.waitForExistence(timeout: 10), "the first machine is Alpine")
    }

    @MainActor
    private func assertBooted(_ app: XCUIApplication) {
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 30), "terminal web view")
        let booting = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Booting'")).firstMatch
        XCTAssertTrue(booting.waitForNonExistence(timeout: 180), "boot finishes")
        XCTAssertFalse(app.staticTexts["The machine stopped"].exists)
        XCTAssertFalse(app.staticTexts["Requires iOS 27 or later"].exists)
    }
}

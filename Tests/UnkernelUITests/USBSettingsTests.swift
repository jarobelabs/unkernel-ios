// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

/// The "USB Serial" section of Settings in a build without the driver, which is
/// every simulator build. The simulated model decides which reason it gives.
final class USBSettingsTests: XCTestCase {
    func testSettingsSaysWhyUSBSerialIsUnavailable() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-UKForceTerminal", "YES"]
        app.launch()
        defer { app.terminate() }

        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20), "Settings button")
        settings.tap()

        let status = app.staticTexts["usb-status"]
        for _ in 0..<8 where !status.exists { app.swipeUp() }
        XCTAssertTrue(status.waitForExistence(timeout: 10), "USB status row")

        // iPads with an M-series chip say the build lacks the driver; everything
        // else says what hardware it takes. Every M-series iPad simulator that
        // Xcode offers is a Pro or an Air.
        let requiresMSeries = "Not supported: requires an M-series iPad"
        let notInBuild = "Not available in this build"
        let name = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertEqual(status.label, requiresMSeries)
        } else if name.contains("(M") {
            XCTAssertEqual(status.label, notInBuild)
        } else {
            XCTAssertTrue([requiresMSeries, notInBuild].contains(status.label), status.label)
        }
    }
}

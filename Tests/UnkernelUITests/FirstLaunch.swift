// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

extension XCUIApplication {
    /// A fresh install starts on the distro chooser; picks Debian there.
    @MainActor
    func chooseDistroIfNeeded() {
        let debian = buttons["distro-debian"]
        if debian.waitForExistence(timeout: 5) { debian.tap() }
    }
}

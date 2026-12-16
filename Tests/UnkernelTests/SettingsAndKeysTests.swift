// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

final class SettingsAndKeysTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let name = "uk-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testFontSizePersistsAndClamps() {
        let defaults = freshDefaults()
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.fontSize, AppSettings.defaultFontSize)
        settings.fontSize = 18
        XCTAssertEqual(AppSettings(defaults: defaults).fontSize, 18)

        settings.fontSize = AppSettings.fontSizeRange.upperBound
        settings.increaseFontSize()
        XCTAssertEqual(settings.fontSize, AppSettings.fontSizeRange.upperBound)

        defaults.set(500, forKey: "terminal.fontSize")
        XCTAssertEqual(AppSettings(defaults: defaults).fontSize, AppSettings.fontSizeRange.upperBound)
    }

    func testPersistDataDefaultsOn() {
        let defaults = freshDefaults()
        XCTAssertTrue(AppSettings(defaults: defaults).persistData)
        AppSettings(defaults: defaults).persistData = false
        XCTAssertFalse(AppSettings(defaults: defaults).persistData)
    }

    func testAccessoryBarKeys() {
        XCTAssertEqual(TerminalKey.accessoryBar.map(\.title), ["esc", "tab", "ctrl", "←", "↑", "↓", "→", "|", "~", "/", "-"])
        XCTAssertEqual(TerminalKey.up.pageKeyName, "up")
        XCTAssertNil(TerminalKey.control.pageKeyName)
        XCTAssertNil(TerminalKey.text("|").pageKeyName)
        XCTAssertTrue(TerminalKey.left.isRepeatable)
        XCTAssertFalse(TerminalKey.escape.isRepeatable)
    }

    func testDistroDisplayName() {
        var info = BuildInfo.fallback
        info.distroImage = "alpine-3.24.4-aec4c39d8fbadfdc"
        XCTAssertEqual(info.distroDisplayName, "Alpine 3.24.4")
    }
}

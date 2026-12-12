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

        settings.fontSize = AppSettings.fontSizeRange.lowerBound
        settings.decreaseFontSize()
        XCTAssertEqual(settings.fontSize, AppSettings.fontSizeRange.lowerBound)
        XCTAssertEqual(AppSettings(defaults: defaults).fontSize, AppSettings.fontSizeRange.lowerBound)

        defaults.set(500, forKey: "terminal.fontSize")
        XCTAssertEqual(AppSettings(defaults: defaults).fontSize, AppSettings.fontSizeRange.upperBound)
    }

    func testDefaultFontSizeIs11() {
        XCTAssertEqual(AppSettings.defaultFontSize, 11)
        XCTAssertEqual(AppSettings(defaults: freshDefaults()).fontSize, 11)
    }

    func testStoredFontSizeIsKept() {
        // 14 was the previous default: a user who saved it keeps it.
        for size in [14, 18] {
            let defaults = freshDefaults()
            defaults.set(size, forKey: "terminal.fontSize")
            XCTAssertEqual(AppSettings(defaults: defaults).fontSize, size)
        }
    }

    func testFontSizeStepsFromDefaultAndPersists() {
        let defaults = freshDefaults()
        let settings = AppSettings(defaults: defaults)
        settings.increaseFontSize()
        XCTAssertEqual(settings.fontSize, 12)
        XCTAssertEqual(AppSettings(defaults: defaults).fontSize, 12)
        settings.decreaseFontSize()
        XCTAssertEqual(settings.fontSize, 11)
        XCTAssertEqual(AppSettings(defaults: defaults).fontSize, 11)
        settings.decreaseFontSize()
        XCTAssertEqual(settings.fontSize, 10)
        XCTAssertEqual(AppSettings(defaults: defaults).fontSize, 10)
    }

    func testInitDoesNotPersistDefaultFontSize() {
        // Only an explicit choice is stored, so a future default change still reaches users who never picked one.
        let defaults = freshDefaults()
        _ = AppSettings(defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "terminal.fontSize"))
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

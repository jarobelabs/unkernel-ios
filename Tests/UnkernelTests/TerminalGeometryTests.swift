// SPDX-License-Identifier: GPL-2.0-or-later

import CoreGraphics
import XCTest

final class TerminalGeometryTests: XCTestCase {
    func testSanitizeAcceptsNormalSizes() {
        XCTAssertEqual(TerminalGeometry.sanitize(cols: 80, rows: 24), .init(cols: 80, rows: 24))
        XCTAssertEqual(TerminalGeometry.sanitize(cols: 80.9, rows: 24.99), .init(cols: 80, rows: 24))
    }

    func testSanitizeRejectsTransientRotationSizes() {
        XCTAssertNil(TerminalGeometry.sanitize(cols: 0, rows: 0))
        XCTAssertNil(TerminalGeometry.sanitize(cols: 1, rows: 24))
        XCTAssertNil(TerminalGeometry.sanitize(cols: 80, rows: 0.5))
        XCTAssertNil(TerminalGeometry.sanitize(cols: .nan, rows: 24))
        XCTAssertNil(TerminalGeometry.sanitize(cols: 80, rows: .infinity))
        XCTAssertNil(TerminalGeometry.sanitize(cols: -3, rows: -1))
    }

    func testSanitizeClampsHugeSizes() {
        XCTAssertEqual(TerminalGeometry.sanitize(cols: 1e9, rows: 1e9), .init(cols: 1000, rows: 500))
    }

    func testUsableSize() {
        XCTAssertTrue(TerminalGeometry.isUsable(CGSize(width: 402, height: 600)))
        XCTAssertFalse(TerminalGeometry.isUsable(.zero))
        XCTAssertFalse(TerminalGeometry.isUsable(CGSize(width: CGFloat.nan, height: 10)))
        XCTAssertFalse(TerminalGeometry.isUsable(CGSize(width: 10, height: 0.5)))
    }

    func testKeyboardOverlap() {
        let screen = CGRect(x: 0, y: 0, width: 402, height: 874)
        let keyboard = CGRect(x: 0, y: 874 - 336, width: 402, height: 336)
        XCTAssertEqual(TerminalGeometry.keyboardOverlap(keyboardFrame: keyboard, bounds: screen), 336)
        // Off-screen (dismissed) and missing frames.
        XCTAssertEqual(TerminalGeometry.keyboardOverlap(keyboardFrame: keyboard.offsetBy(dx: 0, dy: 400), bounds: screen), 0)
        XCTAssertEqual(TerminalGeometry.keyboardOverlap(keyboardFrame: nil, bounds: screen), 0)
        XCTAssertEqual(TerminalGeometry.keyboardOverlap(keyboardFrame: .null, bounds: screen), 0)
        XCTAssertEqual(TerminalGeometry.keyboardOverlap(keyboardFrame: keyboard, bounds: .null), 0)
    }

    func testBarOnlyAboveSoftwareKeyboard() {
        XCTAssertTrue(TerminalGeometry.accessoryBarVisible(keyboardOverlap: 336))
        // Hardware keyboard: only the shortcut bar (or nothing) is on screen.
        XCTAssertFalse(TerminalGeometry.accessoryBarVisible(keyboardOverlap: 69))
        XCTAssertFalse(TerminalGeometry.accessoryBarVisible(keyboardOverlap: 0))
        XCTAssertTrue(TerminalGeometry.accessoryBarVisible(keyboardOverlap: 0, forced: true))
    }

    func testLandscapeBarReservesTerminalTouchArea() {
        XCTAssertEqual(TerminalGeometry.landscapeBarHeight(availableHeight: 120, preferredHeight: 48, compactHeight: 36), 48)
        XCTAssertEqual(TerminalGeometry.landscapeBarHeight(availableHeight: 84, preferredHeight: 48, compactHeight: 36), 40)
        XCTAssertEqual(TerminalGeometry.landscapeBarHeight(availableHeight: 80, preferredHeight: 48, compactHeight: 36), 36)
        XCTAssertEqual(TerminalGeometry.landscapeBarHeight(availableHeight: 64, preferredHeight: 48, compactHeight: 36), 36)
        XCTAssertEqual(TerminalGeometry.landscapeBarHeight(availableHeight: 63, preferredHeight: 48, compactHeight: 36), 0)
    }
}

// SPDX-License-Identifier: GPL-2.0-or-later

import CoreGraphics
import Foundation

/// Pure size rules for the terminal, shared by the host view and (mirrored in
/// web/src/termsize.ts) the page. Rotation and keyboard changes pass through
/// transient sizes (zero, NaN while a transform animates); none of those may
/// reach the page or the guest.
enum TerminalGeometry {
    static let minCols = 2
    static let minRows = 1
    static let maxCols = 1000
    static let maxRows = 500

    /// Software keyboards are taller than this; a hardware keyboard leaves at
    /// most the shortcut / candidate bar (or nothing) on screen.
    static let softwareKeyboardMinHeight: CGFloat = 120
    static let preferredLandscapeTerminalHeight: CGFloat = 44

    /// Trim vertical padding first. Keep the compact key row while there is
    /// still room for a terminal touch area, even below the 44-point target.
    static func landscapeBarHeight(availableHeight: CGFloat, preferredHeight: CGFloat, compactHeight: CGFloat) -> CGFloat {
        let minimumTerminalHeight: CGFloat = 28
        guard availableHeight >= minimumTerminalHeight + compactHeight else { return 0 }
        let remaining = availableHeight - preferredLandscapeTerminalHeight
        return min(preferredHeight, max(compactHeight, remaining))
    }

    struct Size: Equatable, Sendable {
        var cols: Int
        var rows: Int
    }

    /// A usable cols × rows, or nil for NaN, infinite or too-small input.
    static func sanitize(cols: Double, rows: Double) -> Size? {
        guard cols.isFinite, rows.isFinite else { return nil }
        let c = Int(cols.rounded(.down))
        let r = Int(rows.rounded(.down))
        guard c >= minCols, r >= minRows else { return nil }
        return Size(cols: min(c, maxCols), rows: min(r, maxRows))
    }

    /// Whether a view of this size can host a terminal (refits are skipped otherwise).
    static func isUsable(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width >= 1 && size.height >= 1
    }

    /// How much of `bounds` (window coordinates) the keyboard covers, from the
    /// keyboard's end frame; 0 for a missing, empty or off-screen frame.
    static func keyboardOverlap(keyboardFrame: CGRect?, bounds: CGRect) -> CGFloat {
        guard let frame = keyboardFrame, !frame.isNull, !frame.isInfinite,
              frame.height.isFinite, frame.width.isFinite, !bounds.isNull, !bounds.isEmpty
        else { return 0 }
        let overlap = bounds.intersection(frame)
        guard !overlap.isNull, overlap.height.isFinite else { return 0 }
        return max(0, overlap.height)
    }

    /// The accessory bar shows only above a software keyboard.
    static func accessoryBarVisible(keyboardOverlap: CGFloat, forced: Bool = false) -> Bool {
        forced || keyboardOverlap >= softwareKeyboardMinHeight
    }
}

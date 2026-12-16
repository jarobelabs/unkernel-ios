// SPDX-License-Identifier: GPL-2.0-or-later

import SwiftUI
import UIKit

enum Theme {
    /// Matches the page's xterm background (web/src/style.css, main.ts).
    static let terminalBackgroundUI = UIColor(red: 0x0B / 255, green: 0x0E / 255, blue: 0x14 / 255, alpha: 1)
    static let terminalBackground = Color(uiColor: terminalBackgroundUI)
    static let accent = Color(red: 0x7F / 255, green: 0xDB / 255, blue: 0xCA / 255)
}

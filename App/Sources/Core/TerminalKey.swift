// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// The keys on the keyboard accessory bar, and what each sends to the page
/// (window.UK.key(name) for keys whose bytes depend on the terminal's mode,
/// window.UK.input(text) for plain characters).
enum TerminalKey: Hashable, Sendable {
    case escape, tab, control
    case left, up, down, right
    case text(String)

    static let accessoryBar: [TerminalKey] = [
        .escape, .tab, .control, .left, .up, .down, .right,
        .text("|"), .text("~"), .text("/"), .text("-"),
    ]

    var title: String {
        switch self {
        case .escape: "esc"
        case .tab: "tab"
        case .control: "ctrl"
        case .left: "←"
        case .up: "↑"
        case .down: "↓"
        case .right: "→"
        case let .text(t): t
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .escape: "Escape"
        case .tab: "Tab"
        case .control: "Control"
        case .left: "Left arrow"
        case .up: "Up arrow"
        case .down: "Down arrow"
        case .right: "Right arrow"
        case .text("|"): "Pipe"
        case .text("~"): "Tilde"
        case .text("/"): "Slash"
        case .text("-"): "Hyphen"
        case let .text(t): t
        }
    }

    /// The name window.UK.key() takes, for keys the page translates (cursor keys
    /// differ in application-cursor mode, e.g. in vi).
    var pageKeyName: String? {
        switch self {
        case .escape: "esc"
        case .tab: "tab"
        case .left: "left"
        case .up: "up"
        case .down: "down"
        case .right: "right"
        case .control, .text: nil
        }
    }

    var isRepeatable: Bool {
        switch self {
        case .left, .up, .down, .right: true
        default: false
        }
    }
}

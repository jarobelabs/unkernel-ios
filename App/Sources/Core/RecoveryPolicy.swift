// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// What to do when iOS kills the web content process (out of memory): restart
/// automatically once; if it dies again soon after, boot the next machine
/// one memory step lower and ask the user instead of looping.
struct RecoveryPolicy: Equatable, Sendable {
    /// A second kill within this window of the previous one is "again".
    static let repeatWindow: TimeInterval = 120

    enum Decision: Equatable, Sendable {
        /// Restart now with the same memory.
        case autoRestart
        /// Stop: show the card; the next boot uses `stepDown` (one more than before).
        case showCard(stepDown: Int)
    }

    /// Memory steps below the configured size, kept until the user changes memory or resets it.
    var stepDown: Int
    private(set) var lastKill: Date?

    init(stepDown: Int = 0, lastKill: Date? = nil) {
        self.stepDown = max(0, stepDown)
        self.lastKill = lastKill
    }

    mutating func onKill(at now: Date) -> Decision {
        defer { lastKill = now }
        if let last = lastKill, now.timeIntervalSince(last) < Self.repeatWindow {
            stepDown += 1
            return .showCard(stepDown: stepDown)
        }
        return .autoRestart
    }

    /// The user picked another memory size or reset the override.
    mutating func reset() {
        stepDown = 0
        lastKill = nil
    }
}

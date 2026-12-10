// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// What to do when iOS kills the web content process (out of memory).
///
/// - During boot (before the machine reported running): lower guest RAM one
///   step immediately and boot again, at most `maxBootAttempts` boots per app
///   launch; at the smallest size, or out of attempts, show the card.
/// - While running: restart once with the same memory; if it dies again
///   within `repeatWindow`, lower memory one step and show the card instead
///   of looping.
struct RecoveryPolicy: Equatable, Sendable {
    /// A second kill within this window of the previous one is "again".
    static let repeatWindow: TimeInterval = 120
    /// Boots per app launch that may end in a boot-time kill (the first boot included).
    static let maxBootAttempts = 3

    enum Decision: Equatable, Sendable {
        /// Boot again now; `steppedDown` says the next boot has less memory.
        case autoRestart(steppedDown: Bool)
        /// Stop and show the card; the next boot uses the current `stepDown`.
        case showCard(steppedDown: Bool)
    }

    /// Memory steps below the configured size, kept until the user changes memory or resets it.
    var stepDown: Int
    private(set) var lastKill: Date?
    /// Boot-time kills in this app launch.
    private(set) var bootKills = 0

    init(stepDown: Int = 0, lastKill: Date? = nil) {
        self.stepDown = max(0, stepDown)
        self.lastKill = lastKill
    }

    /// - Parameters:
    ///   - duringBoot: the machine had not reported running yet.
    ///   - canStepDown: the next boot's memory is above the smallest size.
    mutating func onKill(at now: Date, duringBoot: Bool, canStepDown: Bool) -> Decision {
        defer { lastKill = now }
        if duringBoot {
            bootKills += 1
            if canStepDown { stepDown += 1 }
            if !canStepDown || bootKills >= Self.maxBootAttempts {
                return .showCard(steppedDown: canStepDown)
            }
            return .autoRestart(steppedDown: true)
        }
        if let last = lastKill, now.timeIntervalSince(last) < Self.repeatWindow {
            if canStepDown { stepDown += 1 }
            return .showCard(steppedDown: canStepDown)
        }
        return .autoRestart(steppedDown: false)
    }

    /// The user picked another memory size or reset the override.
    mutating func reset() {
        stepDown = 0
        lastKill = nil
        bootKills = 0
    }
}

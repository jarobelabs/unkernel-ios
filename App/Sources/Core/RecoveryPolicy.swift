// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

enum StopClassification: String, Codable, Equatable, Sendable {
    case memory
    case unexpected
    case user
}

/// Pure recovery decisions for WebContent termination. Public WebKit APIs do
/// not report a reason, so memory is used only when independent evidence says
/// so; otherwise the first retry keeps RAM and disables JIT.
struct RecoveryPolicy: Equatable, Sendable {
    static let repeatedUnexpectedWindow: TimeInterval = 10 * 60
    static let stableRun: TimeInterval = 10 * 60
    static let minimumUserActivityRun: TimeInterval = 30
    static let maxBootAttempts = 3

    enum StepReason: String, Codable, Equatable, Sendable {
        case memoryEvidence = "memory_evidence"
        case repeatedUnexpected = "repeated_unexpected"
        case bootFailure = "boot_failure"
        case probe
    }

    enum Decision: Equatable, Sendable {
        case restart(memoryMiB: Int, jitEnabled: Bool, steppedDown: Bool, reason: StepReason?)
        case stop(memoryMiB: Int, classification: StopClassification)
    }

    private(set) var lastUnexpected: Date?
    private(set) var lastUnexpectedMiB: Int?
    private(set) var memoryKills = 0
    private(set) var bootKills = 0
    private(set) var stableSameSizeRestarted = false
    /// Classification after applying the repeated-unexpected rule. This lets
    /// callers persist and report the same classification that drove recovery.
    private(set) var effectiveClassification: StopClassification?

    mutating func onTermination(
        at now: Date,
        classification initial: StopClassification,
        duringBoot: Bool,
        currentMiB: Int,
        jitEnabled: Bool,
        safeDefaultMiB: Int,
        lastGoodMiB: Int?,
        secondsSinceReady: TimeInterval?,
        mayDisableJIT: Bool = true
    ) -> Decision {
        if duringBoot { bootKills += 1 }

        var classification = initial
        var repeatedUnexpected = false
        if classification == .unexpected {
            repeatedUnexpected = lastUnexpectedMiB == currentMiB
                && lastUnexpected.map { now.timeIntervalSince($0) <= Self.repeatedUnexpectedWindow } == true
                && !jitEnabled
            lastUnexpected = now
            lastUnexpectedMiB = currentMiB
            if !repeatedUnexpected {
                effectiveClassification = .unexpected
                if bootKills >= Self.maxBootAttempts {
                    let next = Self.nextMemoryMiB(
                        currentMiB: currentMiB, safeDefaultMiB: safeDefaultMiB,
                        lastGoodMiB: lastGoodMiB, memoryKills: memoryKills + 1
                    )
                    return .stop(memoryMiB: next, classification: .unexpected)
                }
                return .restart(memoryMiB: currentMiB, jitEnabled: mayDisableJIT ? false : jitEnabled,
                                steppedDown: false, reason: nil)
            }
            classification = .memory
        }

        guard classification == .memory else {
            effectiveClassification = classification
            return .stop(memoryMiB: currentMiB, classification: classification)
        }
        effectiveClassification = .memory

        let wasStable = (secondsSinceReady ?? 0) >= Self.stableRun
        if wasStable, !stableSameSizeRestarted, lastGoodMiB.map({ $0 >= currentMiB }) == true {
            stableSameSizeRestarted = true
            return .restart(memoryMiB: currentMiB, jitEnabled: jitEnabled, steppedDown: false, reason: nil)
        }

        memoryKills += 1
        if currentMiB <= MemoryPolicy.floor {
            return .stop(memoryMiB: currentMiB, classification: .memory)
        }

        let next = Self.nextMemoryMiB(
            currentMiB: currentMiB, safeDefaultMiB: safeDefaultMiB,
            lastGoodMiB: lastGoodMiB, memoryKills: memoryKills
        )
        let reason: StepReason = repeatedUnexpected ? .repeatedUnexpected : (duringBoot ? .bootFailure : .memoryEvidence)
        if bootKills >= Self.maxBootAttempts {
            return .stop(memoryMiB: next, classification: .memory)
        }
        return .restart(memoryMiB: next, jitEnabled: jitEnabled, steppedDown: next < currentMiB, reason: reason)
    }

    mutating func resetBootKills() { bootKills = 0 }
    mutating func reset() { self = RecoveryPolicy() }

    private static func nextMemoryMiB(
        currentMiB: Int,
        safeDefaultMiB: Int,
        lastGoodMiB: Int?,
        memoryKills: Int
    ) -> Int {
        if let lastGoodMiB, lastGoodMiB < currentMiB { return lastGoodMiB }
        if memoryKills >= 2 { return MemoryPolicy.floor }
        if currentMiB > safeDefaultMiB { return safeDefaultMiB }
        return MemoryPolicy.halvedSize(below: currentMiB)
    }
}

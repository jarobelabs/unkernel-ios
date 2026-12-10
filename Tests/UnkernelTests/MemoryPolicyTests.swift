// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

final class MemoryPolicyTests: XCTestCase {
    private let gib: UInt64 = 1 << 30
    /// Devices report a little less than the marketing size.
    private func gb(_ n: Double) -> UInt64 { UInt64(n * Double(gib) * 0.97) }

    func testPhoneTiers() {
        func phone(_ n: Double) -> Int { MemoryPolicy.recommendedMiB(physicalMemory: gb(n), idiom: .phone, distro: .alpine) }
        XCTAssertEqual(phone(3), 256)
        XCTAssertEqual(phone(4), 384)
        XCTAssertEqual(phone(6), 512)
        XCTAssertEqual(phone(8), 512) // Alpine caps at 512
        XCTAssertEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(8), idiom: .phone, distro: .debian), 768)
        XCTAssertEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(12), idiom: .phone, distro: .debian), 1024)
    }

    func testPadIsOneTierLower() {
        XCTAssertEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(8), idiom: .pad, distro: .debian), 512)
        XCTAssertEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(16), idiom: .pad, distro: .debian), 768)
        XCTAssertEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(6), idiom: .pad, distro: .alpine), 384)
        XCTAssertEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(3), idiom: .pad, distro: .alpine), 256)
    }

    func testDebianFloor() {
        XCTAssertEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(3), idiom: .phone, distro: .debian), 384)
        XCTAssertEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(4), idiom: .pad, distro: .debian), 384)
    }

    func testNeverTheSDKsDesktopGuess() {
        for n in [2.0, 3, 4, 6, 8, 12, 16, 32] {
            for idiom in [MemoryPolicy.Idiom.phone, .pad] {
                for distro in Distro.allCases {
                    XCTAssertLessThanOrEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(n), idiom: idiom, distro: distro), 1024)
                }
            }
        }
    }

    func testUserChoiceAndStepDown() {
        XCTAssertEqual(MemoryPolicy.effectiveMiB(recommended: 768, userChoice: nil, stepDown: 0), 768)
        XCTAssertEqual(MemoryPolicy.effectiveMiB(recommended: 768, userChoice: 2048, stepDown: 0), 2048)
        XCTAssertEqual(MemoryPolicy.effectiveMiB(recommended: 768, userChoice: nil, stepDown: 1), 512)
        XCTAssertEqual(MemoryPolicy.effectiveMiB(recommended: 768, userChoice: nil, stepDown: 2), 384)
        XCTAssertEqual(MemoryPolicy.effectiveMiB(recommended: 768, userChoice: 2048, stepDown: 1), 1536)
        XCTAssertEqual(MemoryPolicy.effectiveMiB(recommended: 768, userChoice: nil, stepDown: 99), 256)
        XCTAssertEqual(MemoryPolicy.effectiveMiB(recommended: 256, userChoice: nil, stepDown: 1), 256)
    }

    func testFallbacksStepDownInOrder() {
        XCTAssertEqual(MemoryPolicy.fallbacks(below: 768), [512, 384, 256])
        XCTAssertEqual(MemoryPolicy.fallbacks(below: 256), [])
    }

    func testSettingsMemoryChoicePersistsAndResetsStepDown() {
        let name = "uk-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertNil(settings.memoryChoice)
        settings.memoryStepDown = 2
        settings.memoryChoice = 1024
        XCTAssertEqual(settings.memoryStepDown, 0)
        let reloaded = AppSettings(defaults: defaults)
        XCTAssertEqual(reloaded.memoryChoice, 1024)
        defaults.set(999, forKey: "machine.memoryMiB")
        XCTAssertNil(AppSettings(defaults: defaults).memoryChoice)
    }
}

final class RecoveryPolicyTests: XCTestCase {
    func testFirstKillRestartsAutomatically() {
        var policy = RecoveryPolicy()
        XCTAssertEqual(policy.onKill(at: Date(timeIntervalSince1970: 1000)), .autoRestart)
        XCTAssertEqual(policy.stepDown, 0)
    }

    func testSecondKillSoonStepsDownAndStops() {
        var policy = RecoveryPolicy()
        let t = Date(timeIntervalSince1970: 1000)
        _ = policy.onKill(at: t)
        XCTAssertEqual(policy.onKill(at: t.addingTimeInterval(60)), .showCard(stepDown: 1))
        XCTAssertEqual(policy.onKill(at: t.addingTimeInterval(100)), .showCard(stepDown: 2))
    }

    func testKillsFarApartKeepRestarting() {
        var policy = RecoveryPolicy()
        let t = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(policy.onKill(at: t), .autoRestart)
        XCTAssertEqual(policy.onKill(at: t.addingTimeInterval(RecoveryPolicy.repeatWindow + 1)), .autoRestart)
        XCTAssertEqual(policy.stepDown, 0)
    }

    func testResetAndPersistedStepDown() {
        var policy = RecoveryPolicy(stepDown: 2)
        XCTAssertEqual(policy.onKill(at: Date()), .autoRestart)
        policy.reset()
        XCTAssertEqual(policy.stepDown, 0)
        XCTAssertNil(policy.lastKill)
        XCTAssertEqual(RecoveryPolicy(stepDown: -3).stepDown, 0)
    }
}

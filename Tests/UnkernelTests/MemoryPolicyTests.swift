// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

final class MemoryPolicyTests: XCTestCase {
    private let gib: UInt64 = 1 << 30
    private func gb(_ n: Double) -> UInt64 { UInt64(n * Double(gib) * 0.97) }

    func testPhoneTiersStayAsBefore() {
        XCTAssertEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(3), idiom: .phone, distro: .debian), 256)
        XCTAssertEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(4), idiom: .phone, distro: .debian), 384)
        XCTAssertEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(6), idiom: .phone, distro: .debian), 512)
        XCTAssertEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(8), idiom: .phone, distro: .debian), 768)
    }

    func testNewIPadTiersAndAlpineCap() {
        XCTAssertEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(4), idiom: .pad, distro: .debian), 512)
        XCTAssertEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(6), idiom: .pad, distro: .debian), 768)
        XCTAssertEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(8), idiom: .pad, distro: .debian), 1024)
        XCTAssertEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(16), idiom: .pad, distro: .alpine), 1024)
        XCTAssertEqual(MemoryPolicy.alpineCap, 1024)
    }

    func testLastGoodCapsAutomaticDefault() {
        XCTAssertEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(8), idiom: .pad, distro: .debian, lastGoodMiB: 768), 768)
        XCTAssertEqual(MemoryPolicy.recommendedMiB(physicalMemory: gb(8), idiom: .pad, distro: .debian, lastGoodMiB: 1536), 1024)
    }

    func testJITIsOnByDefaultAtEverySize() {
        XCTAssertTrue(MemoryPolicy.jitEnabled(idiom: .pad, memoryMiB: 256))
        XCTAssertTrue(MemoryPolicy.jitEnabled(idiom: .phone, memoryMiB: 256))
    }

    func testStepDownAndFallbacks() {
        XCTAssertEqual(MemoryPolicy.effectiveMiB(recommended: 1024, userChoice: nil, stepDown: 1), 768)
        XCTAssertEqual(MemoryPolicy.stepDown(from: 2048, to: 1024), 2)
        XCTAssertEqual(MemoryPolicy.fallbacks(below: 768), [512, 384, 256])
        XCTAssertEqual(MemoryPolicy.halvedSize(below: 768), 384)
    }

    func testFootprintFormulaAndProbeRecommendation() {
        XCTAssertEqual(MemoryPolicy.estimatedFootprintBytes(touchedBytes: 100, jitBytes: 25), Int64(MemoryPolicy.baselineBytes + 150))
        XCTAssertEqual(MemoryPolicy.probeRecommendation(reachedMiB: 1536), 1024)
    }

    func testSettingsMemoryChoicePersistsAndResetsStepDown() {
        let name = "uk-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        settings.memoryStepDown = 2
        settings.memoryChoice = 1024
        XCTAssertEqual(settings.memoryStepDown, 0)
        XCTAssertEqual(AppSettings(defaults: defaults).memoryChoice, 1024)
    }

    func testNewAppBuildClearsPersistedStepDown() {
        let name = "uk-build-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("a-different-build", forKey: "memory.recoveryBuild")
        defaults.set(2, forKey: "machine.memoryStepDown")
        XCTAssertEqual(AppSettings(defaults: defaults).memoryStepDown, 0)
        XCTAssertEqual(defaults.integer(forKey: "machine.memoryStepDown"), 0)
    }
}

final class RecoveryPolicyTests: XCTestCase {
    private let t = Date(timeIntervalSince1970: 1_000)

    private func kill(
        _ policy: inout RecoveryPolicy, at offset: TimeInterval = 0,
        classification: StopClassification = .memory, duringBoot: Bool = true,
        current: Int = 2048, jit: Bool = true, safe: Int = 1024,
        good: Int? = nil, ready: TimeInterval? = nil
    ) -> RecoveryPolicy.Decision {
        policy.onTermination(at: t.addingTimeInterval(offset), classification: classification, duringBoot: duringBoot,
                             currentMiB: current, jitEnabled: jit, safeDefaultMiB: safe,
                             lastGoodMiB: good, secondsSinceReady: ready)
    }

    func testMemoryKillJumpsToLastGood() {
        var policy = RecoveryPolicy()
        XCTAssertEqual(kill(&policy, good: 768), .restart(memoryMiB: 768, jitEnabled: true, steppedDown: true, reason: .bootFailure))
    }

    func testAtMostTwoMemoryKillsReachFloorWithoutKnownGood() {
        var policy = RecoveryPolicy()
        XCTAssertEqual(kill(&policy), .restart(memoryMiB: 1024, jitEnabled: true, steppedDown: true, reason: .bootFailure))
        XCTAssertEqual(kill(&policy, at: 10, current: 1024), .restart(memoryMiB: 256, jitEnabled: true, steppedDown: true, reason: .bootFailure))
    }

    func testUnexpectedKeepsSizeTurnsJITOffThenEscalates() {
        var policy = RecoveryPolicy()
        XCTAssertEqual(kill(&policy, classification: .unexpected, current: 512),
                       .restart(memoryMiB: 512, jitEnabled: false, steppedDown: false, reason: nil))
        XCTAssertEqual(kill(&policy, at: 60, classification: .unexpected, current: 512, jit: false),
                       .restart(memoryMiB: 256, jitEnabled: false, steppedDown: true, reason: .repeatedUnexpected))
        XCTAssertEqual(policy.effectiveClassification, .memory)
    }

    func testStableKnownGoodRestartsOnceAtSameSize() {
        var policy = RecoveryPolicy()
        XCTAssertEqual(kill(&policy, duringBoot: false, current: 1024, good: 1024, ready: 601),
                       .restart(memoryMiB: 1024, jitEnabled: true, steppedDown: false, reason: nil))
        XCTAssertEqual(kill(&policy, at: 20, duringBoot: false, current: 1024, good: 1024, ready: 620),
                       .restart(memoryMiB: 512, jitEnabled: true, steppedDown: true, reason: .memoryEvidence))
    }

    func testStableRunNeedsKnownGoodForSameSizeRetry() {
        var policy = RecoveryPolicy()
        XCTAssertEqual(kill(&policy, duringBoot: false, current: 1024, good: nil, ready: 601),
                       .restart(memoryMiB: 512, jitEnabled: true, steppedDown: true, reason: .memoryEvidence))
    }
}

final class MemoryDiagnosticsTests: XCTestCase {
    private let key = MemoryHistoryKey(deviceModel: "iPad14,3", osMajor: "27", distro: .debian, jitEnabled: true)

    func testLastBadExpiresAfterSevenDaysOrBuildChange() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        var history = MemoryHistory()
        history.markBad(1024, at: now, appBuild: "42", for: key)
        XCTAssertEqual(history.entry(for: key, now: now.addingTimeInterval(6 * 86400), appBuild: "42")?.lastBad?.mib, 1024)
        XCTAssertNil(history.entry(for: key, now: now.addingTimeInterval(8 * 86400), appBuild: "42")?.lastBad)
        XCTAssertNil(history.entry(for: key, now: now, appBuild: "43")?.lastBad)
    }

    func testPerKeyPersistenceRoundTrip() throws {
        var history = MemoryHistory()
        history.markGood(1024, for: key)
        history.markBad(1536, at: Date(timeIntervalSince1970: 5), appBuild: "9", for: key)
        XCTAssertEqual(try JSONDecoder().decode(MemoryHistory.self, from: JSONEncoder().encode(history)), history)
    }

    func testPerKeyAppSettingsPersistenceRoundTrip() {
        let name = "uk-history-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        settings.markMemoryGood(1024, for: key)
        settings.markMemoryBad(1536, for: key, now: Date(timeIntervalSince1970: 10), appBuild: "9")
        let loaded = AppSettings(defaults: defaults).historyEntry(for: key, now: Date(timeIntervalSince1970: 10), appBuild: "9")
        XCTAssertEqual(loaded?.lastGoodMiB, 1024)
        XCTAssertEqual(loaded?.lastBad?.mib, 1536)
    }

    func testGuestReadyControlsBootClassification() {
        XCTAssertTrue(TerminationClassifier.duringBoot(guestReady: false))
        XCTAssertFalse(TerminationClassifier.duringBoot(guestReady: true))
    }

    func testProbeResultParsing() {
        XCTAssertEqual(MemoryProbeResult.parse(["pass": "flooded", "reachedMiB": 1536, "survived": true]),
                       MemoryProbeResult(pass: .flooded, reachedMiB: 1536, survived: true))
        XCTAssertNil(MemoryProbeResult.parse(["pass": "unknown"]))
    }

    func testClassificationNeedsRealEvidence() {
        XCTAssertEqual(TerminationClassifier.classify(memoryWarningInLast60Seconds: false, heartbeat: nil, ceilingBytes: 1000, probeFailure: false), .unexpected)
        XCTAssertEqual(TerminationClassifier.classify(memoryWarningInLast60Seconds: true, heartbeat: nil, ceilingBytes: 1000, probeFailure: false), .memory)
        XCTAssertEqual(TerminationClassifier.classify(memoryWarningInLast60Seconds: false, heartbeat: nil, ceilingBytes: 1000, probeFailure: true), .memory)
    }
}

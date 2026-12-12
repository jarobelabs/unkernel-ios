// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Observation

/// User preferences and small versioned diagnostic records in UserDefaults.
/// No terminal contents, paths, hosts, URLs, or log messages are stored here.
@Observable
final class AppSettings {
    static let fontSizeRange = 9...28
    static let defaultFontSize = 11

    @ObservationIgnored private let defaults: UserDefaults

    var fontSize: Int { didSet { defaults.set(fontSize, forKey: Keys.fontSize) } }
    var persistData: Bool { didSet { defaults.set(persistData, forKey: Keys.persistData) } }
    var networkEnabled: Bool { didSet { defaults.set(networkEnabled, forKey: Keys.network) } }

    var memoryChoice: Int? {
        didSet {
            defaults.set(memoryChoice ?? 0, forKey: Keys.memory)
            if memoryChoice != oldValue { recoveryMiB = nil }
        }
    }
    /// Absolute RAM ceiling chosen by crash recovery. Keeping this in MiB
    /// avoids applying an old relative step count to a newly lowered base.
    var recoveryMiB: Int? { didSet { defaults.set(recoveryMiB ?? 0, forKey: Keys.recoveryMiB) } }

    var shareCrashReports: Bool { didSet { defaults.set(shareCrashReports, forKey: Keys.shareCrashReports) } }
    var shareUsageEvents: Bool { didSet { defaults.set(shareUsageEvents, forKey: Keys.shareUsageEvents) } }

    var memoryHistory: MemoryHistory { didSet { save(memoryHistory, key: Keys.memoryHistory) } }
    var terminationRecords: [TerminationRecord] {
        didSet {
            if terminationRecords.count > 20 { terminationRecords.removeFirst(terminationRecords.count - 20) }
            save(terminationRecords, key: Keys.terminationRecords)
        }
    }
    var allTimeEstimatedPeak: MemoryPeak? { didSet { save(allTimeEstimatedPeak, key: Keys.estimatedPeak) } }
    var allTimeTouchedPeak: MemoryPeak? { didSet { save(allTimeTouchedPeak, key: Keys.touchedPeak) } }
    var probeProgress: MemoryProbeProgress { didSet { save(probeProgress, key: Keys.probeProgress) } }
    var recoveryJITDisabledKeys: Set<String> { didSet { save(recoveryJITDisabledKeys, key: Keys.jitDisabled) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.object(forKey: Keys.fontSize) as? Int
        fontSize = Self.clampFontSize(stored ?? Self.defaultFontSize)
        persistData = defaults.object(forKey: Keys.persistData) as? Bool ?? true
        networkEnabled = defaults.object(forKey: Keys.network) as? Bool ?? true
        shareCrashReports = defaults.object(forKey: Keys.shareCrashReports) as? Bool
            ?? defaults.object(forKey: Keys.legacySendDiagnostics) as? Bool ?? true
        shareUsageEvents = defaults.object(forKey: Keys.shareUsageEvents) as? Bool ?? true
        let storedMemory = defaults.integer(forKey: Keys.memory)
        memoryChoice = MemoryPolicy.options.contains(storedMemory) ? storedMemory : nil
        let appBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        let recoveryBuild = defaults.string(forKey: Keys.recoveryBuild)
        let storedRecovery = defaults.integer(forKey: Keys.recoveryMiB)
        recoveryMiB = recoveryBuild == appBuild && MemoryPolicy.options.contains(storedRecovery) ? storedRecovery : nil
        if recoveryBuild != appBuild {
            defaults.set(0, forKey: Keys.recoveryMiB)
            defaults.set(0, forKey: Keys.legacyMemoryStepDown)
        }
        defaults.set(appBuild, forKey: Keys.recoveryBuild)
        memoryHistory = Self.decode(MemoryHistory.self, defaults: defaults, key: Keys.memoryHistory) ?? MemoryHistory()
        terminationRecords = Self.decode([TerminationRecord].self, defaults: defaults, key: Keys.terminationRecords) ?? []
        allTimeEstimatedPeak = Self.decode(MemoryPeak.self, defaults: defaults, key: Keys.estimatedPeak)
        allTimeTouchedPeak = Self.decode(MemoryPeak.self, defaults: defaults, key: Keys.touchedPeak)
        var restoredProbe = Self.decode(MemoryProbeProgress.self, defaults: defaults, key: Keys.probeProgress) ?? MemoryProbeProgress()
        if let interrupted = restoredProbe.interruptedResult {
            restoredProbe.running = false
            restoredProbe.results.removeAll { $0.pass == interrupted.pass }
            restoredProbe.results.append(interrupted)
            if let data = try? JSONEncoder().encode(restoredProbe) {
                defaults.set(data, forKey: Keys.probeProgress)
                defaults.synchronize()
            }
        }
        probeProgress = restoredProbe
        recoveryJITDisabledKeys = recoveryBuild == appBuild
            ? Self.decode(Set<String>.self, defaults: defaults, key: Keys.jitDisabled) ?? []
            : []
        if recoveryBuild != appBuild { defaults.removeObject(forKey: Keys.jitDisabled) }
    }

    static func clampFontSize(_ size: Int) -> Int {
        min(max(size, fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }

    func increaseFontSize() { fontSize = Self.clampFontSize(fontSize + 1) }
    func decreaseFontSize() { fontSize = Self.clampFontSize(fontSize - 1) }

    func historyEntry(for key: MemoryHistoryKey, now: Date = Date(), appBuild: String) -> MemoryHistoryEntry? {
        memoryHistory.entry(for: key, now: now, appBuild: appBuild)
    }

    func markMemoryGood(_ mib: Int, for key: MemoryHistoryKey) {
        var value = memoryHistory
        value.markGood(mib, for: key)
        memoryHistory = value
    }

    func markMemoryBad(_ mib: Int, for key: MemoryHistoryKey, now: Date = Date(), appBuild: String) {
        var value = memoryHistory
        value.markBad(mib, at: now, appBuild: appBuild, for: key)
        memoryHistory = value
    }

    func pruneMemoryHistory(now: Date = Date(), appBuild: String, osMajor: String? = nil) {
        var value = memoryHistory
        value.pruneBad(now: now, appBuild: appBuild, osMajor: osMajor)
        memoryHistory = value
    }

    func appendTermination(_ record: TerminationRecord) {
        terminationRecords = Array((terminationRecords + [record]).suffix(20))
    }

    func persistProbeProgress(pass: MemoryProbeResult.Pass, reachedMiB: Int) {
        var progress = probeProgress
        progress.running = true
        progress.pass = pass
        progress.reachedMiB = max(0, reachedMiB)
        probeProgress = progress
        defaults.synchronize()
    }

    func beginProbe() {
        probeProgress = MemoryProbeProgress(running: true)
        defaults.synchronize()
    }

    func finishProbe(_ result: MemoryProbeResult) {
        var progress = probeProgress
        progress.running = false
        progress.pass = result.pass
        progress.reachedMiB = result.reachedMiB
        progress.results.removeAll { $0.pass == result.pass }
        progress.results.append(result)
        probeProgress = progress
        defaults.synchronize()
    }

    func jitRecoveryKey(deviceModel: String, osMajor: String, distro: Distro) -> String {
        "\(deviceModel)|\(osMajor)|\(distro.rawValue)"
    }

    func clearJITRecovery(deviceModel: String, osMajor: String, distro: Distro) {
        recoveryJITDisabledKeys.remove(jitRecoveryKey(deviceModel: deviceModel, osMajor: osMajor, distro: distro))
    }

    private func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
        else { defaults.removeObject(forKey: key) }
    }

    private static func decode<T: Decodable>(_ type: T.Type, defaults: UserDefaults, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private enum Keys {
        static let fontSize = "terminal.fontSize"
        static let persistData = "machine.persistData"
        static let network = "machine.network"
        static let memory = "machine.memoryMiB"
        static let recoveryMiB = "machine.recoveryMiB"
        static let legacyMemoryStepDown = "machine.memoryStepDown"
        static let recoveryBuild = "memory.recoveryBuild"
        static let legacySendDiagnostics = "telemetry.sendDiagnostics"
        static let shareCrashReports = "privacy.shareCrashReports"
        static let shareUsageEvents = "privacy.shareUsageEvents"
        static let memoryHistory = "memory.history.v1"
        static let terminationRecords = "memory.terminations.v1"
        static let estimatedPeak = "memory.estimatedPeak.v1"
        static let touchedPeak = "memory.touchedPeak.v1"
        static let probeProgress = "memory.probe.v1"
        static let jitDisabled = "memory.jitDisabled.v1"
    }
}

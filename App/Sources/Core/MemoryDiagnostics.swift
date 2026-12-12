// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

enum GuestBootPhase: String, Codable, CaseIterable, Comparable, Sendable {
    case compile, memory, start, kernel, userland, ready

    static func < (lhs: Self, rhs: Self) -> Bool {
        Self.allCases.firstIndex(of: lhs)! < Self.allCases.firstIndex(of: rhs)!
    }
}

struct MemoryHistoryKey: Codable, Hashable, Sendable {
    let deviceModel: String
    let osMajor: String
    let distro: Distro
    let jitEnabled: Bool
}

struct LastBadMemory: Codable, Equatable, Sendable {
    var mib: Int
    var date: Date
    var appBuild: String

    func isValid(at now: Date, appBuild: String) -> Bool {
        self.appBuild == appBuild && now.timeIntervalSince(date) <= 7 * 24 * 60 * 60
    }
}

struct MemoryHistoryEntry: Codable, Equatable, Sendable {
    var key: MemoryHistoryKey
    var lastGoodMiB: Int?
    var lastBad: LastBadMemory?
}

struct MemoryHistory: Codable, Equatable, Sendable {
    var version = 1
    var entries: [MemoryHistoryEntry] = []

    func entry(for key: MemoryHistoryKey, now: Date, appBuild: String) -> MemoryHistoryEntry? {
        guard var result = entries.first(where: { $0.key == key }) else { return nil }
        if result.lastBad?.isValid(at: now, appBuild: appBuild) != true { result.lastBad = nil }
        return result
    }

    mutating func markGood(_ mib: Int, for key: MemoryHistoryKey) {
        update(key) { $0.lastGoodMiB = max($0.lastGoodMiB ?? 0, mib) }
    }

    mutating func markBad(_ mib: Int, at date: Date, appBuild: String, for key: MemoryHistoryKey) {
        update(key) { $0.lastBad = LastBadMemory(mib: mib, date: date, appBuild: appBuild) }
    }

    mutating func pruneBad(now: Date, appBuild: String, osMajor: String? = nil) {
        for i in entries.indices where entries[i].lastBad?.isValid(at: now, appBuild: appBuild) != true
            || osMajor.map({ entries[i].key.osMajor != $0 }) == true {
            entries[i].lastBad = nil
        }
    }

    private mutating func update(_ key: MemoryHistoryKey, _ body: (inout MemoryHistoryEntry) -> Void) {
        if let i = entries.firstIndex(where: { $0.key == key }) { body(&entries[i]) }
        else {
            var entry = MemoryHistoryEntry(key: key, lastGoodMiB: nil, lastBad: nil)
            body(&entry)
            entries.append(entry)
        }
    }
}

struct MemoryHeartbeat: Codable, Equatable, Sendable {
    var date: Date
    var wasmBytes: Int64
    var guestTouchedBytes: Int64
    var estimatedFootprintBytes: Int64
    var jitLive: Int
    var jitMaxLive: Int
    var jitRetained: Int
    var jitBytes: Int64
    var jitFailed: Int
    var jitRefused: Int
    var imageChunks: Int
    var imageCacheBytes: Int64
    var xtermPendingBytes: Int64
    var scrollbackRows: Int
    var snapshotBytes: Int64
    var performanceUsedBytes: Int64?
    var performanceTotalBytes: Int64?
    var phase: GuestBootPhase
}

struct MemoryPeak: Codable, Equatable, Sendable {
    var bytes: Int64
    var memoryMiB: Int
}

struct TerminationRecord: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var date: Date
    var classification: StopClassification
    var phase: GuestBootPhase
    var memoryMiB: Int
    var jitEnabled: Bool
    var secondsSinceKernelStart: Int?
    var secondsSinceReady: Int?
    var appState: String
    var secondsSinceAppStateChange: Int
    var thermalState: String
    var memoryWarningInLast60Seconds: Bool
    var appAvailableMemoryBytes: Int64
    var heartbeat: MemoryHeartbeat?
}

enum TerminationClassifier {
    static func classify(
        memoryWarningInLast60Seconds: Bool,
        heartbeat: MemoryHeartbeat?,
        ceilingBytes: Int64,
        probeFailure: Bool
    ) -> StopClassification {
        if probeFailure || memoryWarningInLast60Seconds { return .memory }
        if let heartbeat, ceilingBytes > 0,
           Double(heartbeat.estimatedFootprintBytes) >= Double(ceilingBytes) * 0.60 { return .memory }
        return .unexpected
    }

    static func duringBoot(guestReady: Bool) -> Bool { !guestReady }

    static func guestExitClassification(kind: String?) -> StopClassification {
        ["panic", "trap", "fatal"].contains(kind ?? "") ? .unexpected : .user
    }

    static func guestExitIsReboot(kind: String?, code: Int?) -> Bool {
        kind == "reboot" || (kind == "halt" && code == 2)
    }
}

struct MemoryProbeResult: Codable, Equatable, Sendable {
    enum Pass: String, Codable, Hashable, Sendable { case idle, flooded }
    var pass: Pass
    var reachedMiB: Int
    var survived: Bool

    static func parse(_ message: [String: Any]) -> Self? {
        guard let raw = message["pass"] as? String, let pass = Pass(rawValue: raw),
              let reached = (message["reachedMiB"] as? NSNumber)?.intValue,
              let survived = message["survived"] as? Bool else { return nil }
        return Self(pass: pass, reachedMiB: reached, survived: survived)
    }
}

struct MemoryProbeProgress: Codable, Equatable, Sendable {
    var version = 1
    var running = false
    var pass: MemoryProbeResult.Pass = .idle
    var reachedMiB = 0
    var results: [MemoryProbeResult] = []

    var interruptedResult: MemoryProbeResult? {
        running ? MemoryProbeResult(pass: pass, reachedMiB: reachedMiB, survived: false) : nil
    }

    var nextPass: MemoryProbeResult.Pass {
        results.contains(where: { $0.pass == .idle && $0.survived }) ? .flooded : .idle
    }

    var failedBoundaryMiB: Int? {
        results.filter { !$0.survived && $0.reachedMiB > 0 }.map(\.reachedMiB).min()
    }
}

// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// Guest-memory sizing. The fixed WebAssembly.Memory is demand committed, so
/// the useful proxy for WebContent footprint is the guest's touched high-water,
/// not the configured maximum by itself.
enum MemoryPolicy {
    enum Idiom: String, Codable, Sendable { case phone, pad }

    static let options = [256, 384, 512, 768, 1024, 1536, 2048]
    static let floor = 256
    static let alpineCap = 1024
    static let baselineBytes = 120 * 1_048_576
    static let jitFootprintFactor = 2.0

    /// Automatic size before device history is applied.
    static func tierMiB(physicalMemory: UInt64, idiom: Idiom) -> Int {
        let gib = Double(physicalMemory) / Double(1 << 30)
        switch idiom {
        case .phone:
            switch gib {
            case ..<3.5: return 256
            case ..<4.5: return 384
            case ..<6.5: return 512
            case ..<8.5: return 768
            default: return 1024
            }
        case .pad:
            switch gib {
            case ..<5.0: return 512       // 4 GB or less
            case ..<7.0: return 768       // about 6 GB
            default: return 1024          // 8 GB or more
            }
        }
    }

    static func recommendedMiB(
        physicalMemory: UInt64,
        idiom: Idiom,
        distro: Distro,
        lastGoodMiB: Int? = nil
    ) -> Int {
        var mib = tierMiB(physicalMemory: physicalMemory, idiom: idiom)
        if distro == .alpine { mib = min(mib, alpineCap) }
        if let lastGoodMiB { mib = min(mib, lastGoodMiB) }
        return max(mib, floor)
    }

    /// JIT is on by default. A recovery decision may override it for the next
    /// boot; sizing policy does not silently disable it at 256 MiB.
    static func jitEnabled(idiom: Idiom, memoryMiB: Int) -> Bool { true }

    static func effectiveMiB(recommended: Int, userChoice: Int?, stepDown: Int) -> Int {
        let base = userChoice ?? recommended
        guard stepDown > 0 else { return base }
        let ladder = options.filter { $0 < base }
        guard !ladder.isEmpty else { return floor }
        return ladder[max(0, ladder.count - stepDown)]
    }

    static func stepDown(from base: Int, to target: Int) -> Int {
        guard target < base else { return 0 }
        let ladder = options.filter { $0 < base }
        guard let index = ladder.firstIndex(of: target) else { return ladder.count }
        return ladder.count - index
    }

    static func fallbacks(below mib: Int) -> [Int] {
        options.filter { $0 < mib }.reversed()
    }

    static func zram(for distro: Distro) -> Bool { true }

    /// Conservative public-API estimate used only to classify a termination.
    /// WebKit does not expose the real WebContent ceiling.
    static func ceilingEstimateBytes(physicalMemory: UInt64, idiom: Idiom) -> Int64 {
        let gib = Double(physicalMemory) / Double(1 << 30)
        if idiom == .pad && gib >= 7 { return 4 * 1_073_741_824 }
        return Int64(gib >= 5 ? 2_048 : 1_536) * 1_048_576
    }

    static func estimatedFootprintBytes(touchedBytes: Int64, jitBytes: Int64) -> Int64 {
        Int64(baselineBytes) + max(0, touchedBytes) + Int64(Double(max(0, jitBytes)) * jitFootprintFactor)
    }

    static func halvedSize(below mib: Int) -> Int {
        let target = max(floor, mib / 2)
        return options.last(where: { $0 <= target }) ?? floor
    }

    static func probeRecommendation(reachedMiB: Int) -> Int {
        let target = Int(Double(max(0, reachedMiB)) * 0.8)
        return options.last(where: { $0 <= target }) ?? floor
    }
}

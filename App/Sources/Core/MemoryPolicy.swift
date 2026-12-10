// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// How much guest RAM to give the virtual machine. The guest's RAM is one
/// WebAssembly.Memory of exactly that size, inside WebKit's web content
/// process; Linux fills free RAM with page cache, so over time the process's
/// footprint approaches baseline (~250 MB: compiled kernel, page, image
/// cache) + the whole guest RAM. Measured with the real kernel in Node 24:
/// see README, "Memory". iOS kills (jetsams) the web content process when its
/// footprint passes a limit that depends on the device, far below physical
/// RAM, and lower on iPad (Stage Manager, multitasking) relative to RAM.
///
/// The SDK's own guess (autoMemoryMiB) is never used: WKWebView has no
/// navigator.deviceMemory, and an iPad WKWebView reports a Mac user agent, so
/// the guess can be 2048 MiB on an iPad.
enum MemoryPolicy {
    enum Idiom: Sendable { case phone, pad }

    /// The choices offered in Settings (and the step-down ladder).
    static let options = [256, 384, 512, 768, 1024, 1536, 2048]
    /// The automatic tiers, smallest first.
    static let tiers = [256, 384, 512, 768, 1024]
    /// Debian's floor: it boots and runs a shell at 256, but apt's indexes and
    /// installs need headroom (unkernel.dev boots it at 512 on phones).
    static let debianFloor = 384
    /// Alpine is small; more than this only feeds the page cache.
    static let alpineCap = 512

    /// The automatic size for this device and distro.
    static func recommendedMiB(physicalMemory: UInt64, idiom: Idiom, distro: Distro) -> Int {
        let gib = Double(physicalMemory) / Double(1 << 30)
        var index: Int
        switch gib {
        case ..<3.5: index = 0 // <= 3 GB
        case ..<4.5: index = 1 // 4 GB
        case ..<6.5: index = 2 // 6 GB
        case ..<8.5: index = 3 // 8 GB
        default: index = 4 // more
        }
        if idiom == .pad { index = max(0, index - 1) }
        var mib = tiers[index]
        switch distro {
        case .alpine: mib = min(mib, alpineCap)
        case .debian: mib = max(mib, debianFloor)
        }
        return mib
    }

    /// What to boot with: the user's choice (nil = automatic) stepped down
    /// `stepDown` places on the options ladder after repeated memory kills.
    static func effectiveMiB(recommended: Int, userChoice: Int?, stepDown: Int) -> Int {
        let base = userChoice ?? recommended
        guard stepDown > 0 else { return base }
        let ladder = options.filter { $0 < base }
        guard !ladder.isEmpty else { return options[0] }
        return ladder[max(0, ladder.count - stepDown)]
    }

    /// Smaller sizes the SDK tries, in order, if allocating `mib` fails.
    static func fallbacks(below mib: Int) -> [Int] {
        options.filter { $0 < mib }.reversed()
    }

    /// Compressed swap in guest RAM (SDK `zram: true`, half the memory as a
    /// zram device). It cannot raise the host footprint (the
    /// WebAssembly.Memory is fixed), costs nothing until the guest swaps, and
    /// turns guest out-of-memory kills (apt, compilers) into slower progress.
    static func zram(for distro: Distro) -> Bool { true }
}

// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Observation

/// User preferences, persisted in UserDefaults.
@Observable
final class AppSettings {
    static let fontSizeRange = 9...28
    static let defaultFontSize = 11

    private let defaults: UserDefaults

    var fontSize: Int {
        didSet { defaults.set(fontSize, forKey: Keys.fontSize) }
    }

    /// Attach the persistent data disk (the guest's changes survive restarts). Applies at the next boot.
    var persistData: Bool {
        didSet { defaults.set(persistData, forKey: Keys.persistData) }
    }

    /// Give the guest real network access through this device. Default on, like unkernel.dev. Applies at the next boot.
    var networkEnabled: Bool {
        didSet { defaults.set(networkEnabled, forKey: Keys.network) }
    }

    /// Guest RAM in MiB chosen in Settings; nil = automatic (MemoryPolicy). Applies at the next boot.
    var memoryChoice: Int? {
        didSet {
            defaults.set(memoryChoice ?? 0, forKey: Keys.memory)
            if memoryChoice != oldValue { memoryStepDown = 0 }
        }
    }

    /// Temporary steps below the chosen memory after repeated out-of-memory kills (RecoveryPolicy).
    var memoryStepDown: Int {
        didSet { defaults.set(memoryStepDown, forKey: Keys.memoryStepDown) }
    }

    /// The distribution to boot. Applies at the next boot.
    var distro: Distro {
        didSet { defaults.set(distro.rawValue, forKey: Keys.distro) }
    }

    /// Send anonymous crash reports (App Privacy: Crash Data, not linked). Default on, so crash
    /// reporting is opt-out. Telemetry reads it once at launch, so it applies at the next launch.
    var shareCrashReports: Bool {
        didSet { defaults.set(shareCrashReports, forKey: Keys.shareCrashReports) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.object(forKey: Keys.fontSize) as? Int
        fontSize = Self.clampFontSize(stored ?? Self.defaultFontSize)
        persistData = defaults.object(forKey: Keys.persistData) as? Bool ?? true
        networkEnabled = defaults.object(forKey: Keys.network) as? Bool ?? true
        shareCrashReports = defaults.object(forKey: Keys.shareCrashReports) as? Bool
            ?? defaults.object(forKey: Keys.legacySendDiagnostics) as? Bool ?? true
        distro = (defaults.string(forKey: Keys.distro)).flatMap(Distro.init(rawValue:)) ?? .default
        let storedMemory = defaults.integer(forKey: Keys.memory)
        memoryChoice = MemoryPolicy.options.contains(storedMemory) ? storedMemory : nil
        memoryStepDown = max(0, defaults.integer(forKey: Keys.memoryStepDown))
    }

    static func clampFontSize(_ size: Int) -> Int {
        min(max(size, fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }

    func increaseFontSize() { fontSize = Self.clampFontSize(fontSize + 1) }
    func decreaseFontSize() { fontSize = Self.clampFontSize(fontSize - 1) }

    private enum Keys {
        static let fontSize = "terminal.fontSize"
        static let persistData = "machine.persistData"
        static let network = "machine.network"
        static let distro = "machine.distro"
        static let memory = "machine.memoryMiB"
        static let memoryStepDown = "machine.memoryStepDown"
        static let legacySendDiagnostics = "telemetry.sendDiagnostics"
        static let shareCrashReports = "privacy.shareCrashReports"
    }
}

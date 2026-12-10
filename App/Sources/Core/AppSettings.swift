// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Observation

/// User preferences, persisted in UserDefaults.
@Observable
final class AppSettings {
    static let fontSizeRange = 9...28
    static let defaultFontSize = 14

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

    /// Send crash reports, and let a shake open the bug report sheet (Sentry,
    /// App/Sources/Telemetry). Takes effect immediately. Only does anything in
    /// builds that have a Sentry DSN (TestFlight / App Store).
    var sendDiagnostics: Bool {
        didSet { defaults.set(sendDiagnostics, forKey: Keys.sendDiagnostics) }
    }

    /// A random UUID made on first launch and kept in UserDefaults: the only
    /// user identifier sent with reports. Not derived from the device or the
    /// user; deleting the app resets it.
    let installationID: String

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.object(forKey: Keys.fontSize) as? Int
        fontSize = Self.clampFontSize(stored ?? Self.defaultFontSize)
        persistData = defaults.object(forKey: Keys.persistData) as? Bool ?? true
        networkEnabled = defaults.object(forKey: Keys.network) as? Bool ?? true
        distro = (defaults.string(forKey: Keys.distro)).flatMap(Distro.init(rawValue:)) ?? .default
        let storedMemory = defaults.integer(forKey: Keys.memory)
        memoryChoice = MemoryPolicy.options.contains(storedMemory) ? storedMemory : nil
        memoryStepDown = max(0, defaults.integer(forKey: Keys.memoryStepDown))
        sendDiagnostics = defaults.object(forKey: Keys.sendDiagnostics) as? Bool ?? true
        if let stored = defaults.string(forKey: Keys.installationID), UUID(uuidString: stored) != nil {
            installationID = stored
        } else {
            installationID = UUID().uuidString
            defaults.set(installationID, forKey: Keys.installationID)
        }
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
        static let sendDiagnostics = "telemetry.sendDiagnostics"
        static let installationID = "telemetry.installationID"
    }
}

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

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.object(forKey: Keys.fontSize) as? Int
        fontSize = Self.clampFontSize(stored ?? Self.defaultFontSize)
        persistData = defaults.object(forKey: Keys.persistData) as? Bool ?? true
    }

    static func clampFontSize(_ size: Int) -> Int {
        min(max(size, fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }

    func increaseFontSize() { fontSize = Self.clampFontSize(fontSize + 1) }
    func decreaseFontSize() { fontSize = Self.clampFontSize(fontSize - 1) }

    private enum Keys {
        static let fontSize = "terminal.fontSize"
        static let persistData = "machine.persistData"
    }
}

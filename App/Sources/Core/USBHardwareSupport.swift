// SPDX-License-Identifier: GPL-2.0-or-later

/// Why this build or device cannot use USB serial devices at all.
nonisolated enum USBUnsupportedReason: Equatable, Sendable {
    /// DriverKit on iPadOS requires an iPad with an M-series chip.
    case requiresMSeries
    /// The hardware could, but this build was made without the driver.
    case driverNotIncluded
}

/// Whether the hardware can run a DriverKit driver.
nonisolated enum USBHardwareSupport {
    /// Every iPad from hardware generation 13 on that has an A-series chip
    /// (identifiers and chips from Xcode 27.2's device_traits.db).
    static let aSeriesModels: Set<String> = [
        "iPad13,1", "iPad13,2",   // Air (4th gen), A14
        "iPad13,18", "iPad13,19", // iPad (10th gen), A14
        "iPad14,1", "iPad14,2",   // mini (6th gen), A15
        "iPad15,7", "iPad15,8",   // iPad (A16)
        "iPad16,1", "iPad16,2",   // mini (A17 Pro)
        "iPad19,1", "iPad19,2",   // mini (A20 Pro)
    ]

    /// No public API reports the chip, so this goes by model identifier. It
    /// lists what is excluded rather than what is allowed, so a future M-series
    /// iPad is not rejected. The cost: an A-series iPad released later is
    /// accepted until it is added above, and shows activation as unknown.
    static func supportsDriverKit(machine: String) -> Bool {
        guard machine.hasPrefix("iPad"),
              let generation = Int(machine.dropFirst(4).prefix { $0 != "," }),
              generation >= 13 else { return false }
        return !aSeriesModels.contains(machine)
    }

    /// nil when the live driver transport should be used. The hardware is
    /// checked first: a driver never helps a device that cannot run one.
    static func unsupportedReason(machine: String, driverIncluded: Bool) -> USBUnsupportedReason? {
        guard supportsDriverKit(machine: machine) else { return .requiresMSeries }
        return driverIncluded ? nil : .driverNotIncluded
    }
}

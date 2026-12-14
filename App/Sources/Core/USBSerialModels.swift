// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

nonisolated enum USBChip: UInt8, Sendable {
    case cdcACM = 1
    case cp210x = 2
    case ch34x = 3
    case ftdi = 4

    var displayName: String {
        switch self {
        case .cdcACM: "CDC-ACM serial"
        case .cp210x: "CP210x serial"
        case .ch34x: "CH34x serial"
        case .ftdi: "FTDI serial"
        }
    }
}

nonisolated enum USBParity: UInt8, Sendable {
    case none = 0, odd, even, mark, space
}

nonisolated enum USBStopBits: UInt8, Sendable {
    case one = 0, onePointFive, two
}

nonisolated struct USBLineCoding: Equatable, Sendable {
    var baudRate: UInt32
    var dataBits: UInt8 = 8
    var parity: USBParity = .none
    var stopBits: USBStopBits = .one
}

/// One serial function of an attached device.
nonisolated struct USBSerialDevice: Identifiable, Equatable, Sendable {
    /// New for every attach.
    let id: UUID
    let vendorID: UInt16
    let productID: UInt16
    let chip: USBChip
    let manufacturer: String?
    let product: String?
    let serialNumber: String?
    let busNumber: UInt8
    let address: UInt8
    let interfaceNumber: UInt8
    /// The raw 18-byte device descriptor.
    let deviceDescriptor: Data
    /// The raw configuration descriptor, all wTotalLength bytes.
    let configurationDescriptor: Data

    var name: String { product ?? chip.displayName }
    /// "10c4:ea60", as lsusb writes it.
    var hardwareID: String { String(format: "%04x:%04x", vendorID, productID) }
}

nonisolated enum USBSerialError: Error, Equatable, Sendable {
    case unsupported
    /// The device was unplugged, or the driver went away.
    case detached
    case closed
    /// Another open, read or write holds the port.
    case busy
    case invalidArgument
    /// Any other IOReturn.
    case driver(Int32)
}

nonisolated enum USBSerialEvent: Equatable, Sendable {
    case attached(USBSerialDevice)
    case detached(UUID)
}

/// What the app can say about USB serial right now.
nonisolated enum USBSerialStatus: Equatable, Sendable {
    case unsupported(USBUnsupportedReason)
    /// Nothing is plugged in and iPadOS has no API that says whether the
    /// driver is switched on.
    case activationUnknown
    case driverDisabled
    /// The driver is known to run; nothing is plugged in.
    case ready
    case attached([USBSerialDevice])

    var title: String {
        switch self {
        case .unsupported(.requiresMSeries): "Not supported: requires an M-series iPad"
        case .unsupported(.driverNotIncluded): "Not available in this build"
        case .activationUnknown: "No device detected"
        case .driverDisabled: "Driver turned off"
        case .ready: "Ready"
        case .attached(let devices): devices.count == 1 ? "1 device attached" : "\(devices.count) devices attached"
        }
    }

    var detail: String {
        switch self {
        case .unsupported(.requiresMSeries):
            "USB serial devices use a driver that iPadOS only runs on iPads with an M-series chip."
        case .unsupported(.driverNotIncluded):
            "This version of Unkernel was built without the USB serial driver."
        case .activationUnknown:
            "Turn the driver on in Settings › Unkernel › Drivers, then plug in an adapter. iPadOS does not say whether the driver is on until a device is detected."
        case .driverDisabled:
            "Turn the driver on in Settings › Unkernel › Drivers."
        case .ready:
            "Plug in a USB serial adapter or development board."
        case .attached:
            "Detected by the Unkernel USB driver."
        }
    }

    /// Whether switching the driver on in Settings could change anything.
    var offersDriverSettings: Bool {
        self == .activationUnknown || self == .driverDisabled
    }
}

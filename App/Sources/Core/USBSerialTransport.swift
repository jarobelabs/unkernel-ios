// SPDX-License-Identifier: GPL-2.0-or-later
//
// The seam between USBSerialManager and the driver: the live IOKit transport
// (App/Sources/USB, opt-in builds only), the unsupported one below, and the
// tests' fake.

import Foundation

/// What a transport knows about the driver.
nonisolated enum USBDriverActivation: Equatable, Sendable {
    case unavailable(USBUnsupportedReason)
    /// No evidence either way.
    case unknown
    case disabled
    case enabled
}

nonisolated struct USBSerialSnapshot: Equatable, Sendable {
    var activation: USBDriverActivation
    var devices: [USBSerialDevice] = []
}

/// An open serial port. Once the device is detached or the port closed, every
/// pending and later call throws.
nonisolated protocol USBSerialPort: AnyObject, Sendable {
    var deviceID: UUID { get }
    func setLineCoding(_ coding: USBLineCoding) async throws
    /// Changes only the lines given; both together change in one request.
    func setControlLines(dtr: Bool?, rts: Bool?) async throws
    /// Waits for at least one byte and returns at most `maxLength`.
    func read(maxLength: Int) async throws -> Data
    /// Returns once every byte has been sent.
    func write(_ data: Data) async throws
    func close() async
    /// The device is gone. Called by USBSerialManager.
    func detach() async
}

@MainActor
protocol USBSerialTransport: AnyObject {
    var snapshot: USBSerialSnapshot { get }
    /// `onChange` runs after the snapshot changes.
    func start(onChange: @escaping @MainActor () -> Void)
    func open(_ id: UUID) async throws -> any USBSerialPort
}

/// For devices and builds that cannot use the driver.
@MainActor
final class UnsupportedUSBSerialTransport: USBSerialTransport {
    let snapshot: USBSerialSnapshot

    init(reason: USBUnsupportedReason) {
        snapshot = USBSerialSnapshot(activation: .unavailable(reason))
    }

    func start(onChange: @escaping @MainActor () -> Void) {}

    func open(_ id: UUID) async throws -> any USBSerialPort {
        throw USBSerialError.unsupported
    }
}

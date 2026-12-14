// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Observation

/// The app's USB serial devices: what is attached, whether the driver can be
/// used, and ports to talk through.
@MainActor
@Observable
final class USBSerialManager {
    private(set) var status: USBSerialStatus = .activationUnknown
    private(set) var devices: [USBSerialDevice] = []

    @ObservationIgnored private let transport: any USBSerialTransport
    @ObservationIgnored private var ports: [UUID: any USBSerialPort] = [:]
    @ObservationIgnored private var observers: [UUID: AsyncStream<USBSerialEvent>.Continuation] = [:]
    @ObservationIgnored private var isStarted = false
    /// A device has been seen, so the driver is known to be on.
    @ObservationIgnored private var hasSeenDriver = false

    init(transport: any USBSerialTransport) {
        self.transport = transport
        apply()
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        transport.start { [weak self] in self?.apply() }
        apply()
    }

    /// The person may switch the driver off while the app is in the background,
    /// so what was learned before no longer counts.
    func forgetActivation() {
        hasSeenDriver = false
        apply()
    }

    /// Attach and detach events, starting with the devices already attached.
    func events() -> AsyncStream<USBSerialEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: USBSerialEvent.self)
        let key = UUID()
        observers[key] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.observers[key] = nil }
        }
        for device in devices { continuation.yield(.attached(device)) }
        return stream
    }

    /// Opens a port. It is exclusive: a second open throws `.busy` until the
    /// first is closed.
    func open(_ id: UUID) async throws -> any USBSerialPort {
        guard isAttached(id) else { throw USBSerialError.detached }
        let port = try await transport.open(id)
        // The device may have gone while the driver was opening it.
        guard isAttached(id) else {
            await port.detach()
            throw USBSerialError.detached
        }
        ports[id] = port
        return port
    }

    private func isAttached(_ id: UUID) -> Bool {
        devices.contains { $0.id == id }
    }

    private func apply() {
        let snapshot = transport.snapshot
        let old = devices
        devices = snapshot.devices
        if !devices.isEmpty { hasSeenDriver = true }
        if snapshot.activation == .disabled { hasSeenDriver = false }

        for device in old where !isAttached(device.id) {
            if let port = ports.removeValue(forKey: device.id) {
                Task { await port.detach() }
            }
            publish(.detached(device.id))
        }
        for device in devices where !old.contains(where: { $0.id == device.id }) {
            publish(.attached(device))
        }

        status = switch snapshot.activation {
        case .unavailable(let reason): .unsupported(reason)
        case _ where !devices.isEmpty: .attached(devices)
        case .disabled: .driverDisabled
        case .enabled: .ready
        case .unknown: hasSeenDriver ? .ready : .activationUnknown
        }
    }

    private func publish(_ event: USBSerialEvent) {
        for observer in observers.values { observer.yield(event) }
    }
}

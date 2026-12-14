// SPDX-License-Identifier: GPL-2.0-or-later

#if UK_DRIVERKIT && !targetEnvironment(simulator)
import Foundation
import os

/// Watches the IORegistry for UnkernelUSBDriver services, one per serial
/// function. iPadOS has no API that says whether the driver is switched on, so
/// with no service the activation is unknown, never "disabled".
@MainActor
final class IOKitUSBSerialTransport: USBSerialTransport {
    private static let log = Logger(subsystem: "dev.jarobe.unkernel", category: "usb")
    /// The IOUserClass in the driver's Info.plist.
    private static let driverName = "UnkernelUSBDriver"

    private(set) var snapshot = USBSerialSnapshot(activation: .unknown)
    private var onChange: (@MainActor () -> Void)?
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    /// By registry entry id.
    private var services: [UInt64: (service: io_service_t, device: USBSerialDevice)] = [:]

    /// The transport lives as long as the app, so nothing is torn down.
    func start(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        watch(port, kIOFirstMatchNotification) { context, iterator in
            guard let context else { return }
            let transport = Unmanaged<IOKitUSBSerialTransport>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { transport.matched(iterator) }
        }
        watch(port, kIOTerminatedNotification) { context, iterator in
            guard let context else { return }
            let transport = Unmanaged<IOKitUSBSerialTransport>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { transport.terminated(iterator) }
        }
    }

    func open(_ id: UUID) async throws -> any USBSerialPort {
        guard let entry = services.values.first(where: { $0.device.id == id }) else {
            throw USBSerialError.detached
        }
        let channel = try IOKitUSBSerialChannel(service: entry.service)
        do {
            try channel.open()
        } catch {
            channel.invalidate()
            throw error
        }
        return USBSerialDriverPort(deviceID: id, channel: channel)
    }

    private func watch(_ port: IONotificationPortRef, _ type: String, _ callback: IOServiceMatchingCallback) {
        var iterator: io_iterator_t = 0
        let result = IOServiceAddMatchingNotification(
            port, type, IOServiceNameMatching(Self.driverName), callback,
            Unmanaged.passUnretained(self).toOpaque(), &iterator)
        guard result == KERN_SUCCESS else {
            Self.log.error("IOServiceAddMatchingNotification failed: \(result)")
            return
        }
        iterators.append(iterator)
        // Draining the iterator delivers what already matches and arms it.
        callback(Unmanaged.passUnretained(self).toOpaque(), iterator)
    }

    private func matched(_ iterator: io_iterator_t) {
        while case let service = IOIteratorNext(iterator), service != 0 {
            var entry: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &entry) == KERN_SUCCESS,
                  services[entry] == nil,
                  let device = describe(service) else {
                IOObjectRelease(service)
                continue
            }
            services[entry] = (service, device)
        }
        publish()
    }

    private func terminated(_ iterator: io_iterator_t) {
        while case let service = IOIteratorNext(iterator), service != 0 {
            var entry: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(service, &entry) == KERN_SUCCESS,
               let gone = services.removeValue(forKey: entry) {
                IOObjectRelease(gone.service)
            }
            IOObjectRelease(service)
        }
        publish()
    }

    private func describe(_ service: io_service_t) -> USBSerialDevice? {
        do {
            let channel = try IOKitUSBSerialChannel(service: service)
            defer { channel.invalidate() }
            return USBSerialWire.device(id: UUID(), info: try channel.info(),
                                        configuration: try channel.configurationDescriptor())
        } catch {
            Self.log.error("cannot read a USB serial device: \(String(describing: error))")
            return nil
        }
    }

    private func publish() {
        let devices = services.sorted { $0.key < $1.key }.map(\.value.device)
        snapshot = USBSerialSnapshot(activation: devices.isEmpty ? .unknown : .enabled, devices: devices)
        onChange?()
    }
}
#endif

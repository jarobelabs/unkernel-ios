// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import os
import UIKit

extension USBSerialManager {
    static let shared = USBSerialManager(transport: liveTransport())

    private static func liveTransport() -> any USBSerialTransport {
        #if UK_DRIVERKIT && !targetEnvironment(simulator)
        if UIDevice.current.userInterfaceIdiom == .pad {
            return IOKitUSBSerialTransport()
        }
        #endif
        return UnsupportedUSBSerialTransport()
    }
}

#if UK_DRIVERKIT && !targetEnvironment(simulator)

private nonisolated func serialServices() -> CFMutableDictionary {
    let matching = IOServiceMatching("IOUserService")!
    let properties = ["UKUSBSerial": true, "IOUserServerName": "dev.jarobe.unkernel.usb"] as CFDictionary
    CFDictionarySetValue(matching, Unmanaged.passUnretained("IOPropertyMatch" as CFString).toOpaque(),
                         Unmanaged.passUnretained(properties).toOpaque())
    return matching
}

@MainActor
private final class IOKitUSBSerialTransport: USBSerialTransport {
    private let registry = USBSerialRegistry()

    func snapshot() async -> USBSerialStatus { await registry.snapshot() }

    func invalidateActivationEvidence() async { await registry.invalidateActivationEvidence() }

    func open(_ id: USBSerialPort.ID) async throws -> any USBSerialConnection {
        try await registry.open(id)
    }

    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let notification = USBSerialNotifications(continuation)
        continuation.onTermination = { _ in
            Task { @MainActor in notification.stop() }
        }
        return stream
    }
}

@MainActor
private final class USBSerialNotifications {
    private let continuation: AsyncStream<Void>.Continuation
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []

    init(_ continuation: AsyncStream<Void>.Continuation) {
        self.continuation = continuation
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        let context = Unmanaged.passUnretained(self).toOpaque()
        for notification in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let status = IOServiceAddMatchingNotification(port, notification, serialServices(), { context, iterator in
                MainActor.assumeIsolated {
                    guard let context else { return }
                    let observer = Unmanaged<USBSerialNotifications>.fromOpaque(context).takeUnretainedValue()
                    observer.drain(iterator)
                    observer.continuation.yield()
                }
            }, context, &iterator)
            if status == KERN_SUCCESS {
                iterators.append(iterator)
                drain(iterator) // Drain the initial iterator to arm the notification.
            }
        }
    }

    func stop() {
        guard let port else { return }
        IONotificationPortSetDispatchQueue(port, nil)
        for iterator in iterators { IOObjectRelease(iterator) }
        IONotificationPortDestroy(port)
        iterators.removeAll()
        self.port = nil
    }

    private func drain(_ iterator: io_iterator_t) {
        while case let service = IOIteratorNext(iterator), service != 0 { IOObjectRelease(service) }
    }
}

private actor USBSerialRegistry {
    private let queue = DispatchSerialQueue(label: "dev.jarobe.unkernel.usb.registry")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var observedDriver = false
    private var metadataByID: [USBSerialPort.ID: USBSerialPort] = [:]
    private struct Session { weak var value: USBSerialUserConnection? }
    private var connections: [USBSerialPort.ID: Session] = [:]

    func invalidateActivationEvidence() { observedDriver = false }

    func snapshot() -> USBSerialStatus {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, serialServices(), &iterator) == KERN_SUCCESS else {
            return .activationUnknown
        }
        defer { IOObjectRelease(iterator) }
        var ports: [USBSerialPort] = []
        var present: Set<UInt64> = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS else { continue }
            guard present.insert(id).inserted else { continue }
            if let metadata = metadataByID[id] ?? readMetadata(service, id: id) {
                metadataByID[id] = metadata
                ports.append(metadata)
            }
        }
        metadataByID = metadataByID.filter { present.contains($0.key) }
        for id in Set(connections.keys).subtracting(present) {
            // Remove first so a concurrent snapshot cannot invalidate a replacement.
            if let connection = connections.removeValue(forKey: id)?.value {
                connection.detach()
            }
        }
        if !ports.isEmpty {
            observedDriver = true
            return .attached(ports.sorted { $0.id < $1.id })
        }
        // A successful connection proves the driver ran. With no service,
        // iPadOS exposes no public query for the Settings toggle.
        return observedDriver && present.isEmpty ? .ready : .activationUnknown
    }

    func open(_ id: USBSerialPort.ID) throws -> USBSerialUserConnection {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
        guard service != 0 else { throw USBSerialError.detached }
        defer { IOObjectRelease(service) }
        let connection = try connect(service)
        do {
            try USBSerialRPC.call(connection, UKUSBOpen)
        } catch {
            IOServiceClose(connection)
            throw error
        }
        let session = USBSerialUserConnection(connection)
        connections[id] = Session(value: session)
        return session
    }

    private func connect(_ service: io_service_t) throws -> io_connect_t {
        var connection: io_connect_t = 0
        try USBSerialRPC.check(IOServiceOpen(service, mach_task_self_, 0, &connection))
        return connection
    }

    private func readMetadata(_ service: io_service_t, id: USBSerialPort.ID) -> USBSerialPort? {
        guard let connection = try? connect(service) else { return nil }
        defer { IOServiceClose(connection) }
        return try? USBSerialRPC.metadata(connection, id: id)
    }
}

private actor USBSerialUserConnection: USBSerialConnection {
    // IOKit calls are synchronous. Keep them off Swift's cooperative pool.
    private let queue = DispatchSerialQueue(label: "dev.jarobe.unkernel.usb.connection")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let detached = OSAllocatedUnfairLock(initialState: false)
    private var connection: io_connect_t

    init(_ connection: io_connect_t) { self.connection = connection }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    func close() {
        try? call(UKUSBClose, [])
        invalidate()
    }

    nonisolated func detach() {
        detached.withLock { $0 = true }
        Task { await invalidate() }
    }

    private func invalidate() {
        if connection != 0 { IOServiceClose(connection) }
        connection = 0
    }

    func setLineCoding(_ coding: USBSerialLineCoding) throws {
        try call(UKUSBLineCoding, [UInt64(coding.baud), UInt64(coding.dataBits),
                                  UInt64(coding.parity.rawValue), UInt64(coding.stopBits.rawValue)])
    }

    func setDTR(_ enabled: Bool) throws { try call(UKUSBModem, [1, enabled ? 1 : 0]) }
    func setRTS(_ enabled: Bool) throws { try call(UKUSBModem, [2, enabled ? 2 : 0]) }

    func read(maxBytes: Int, timeoutMilliseconds: Int) throws -> Data {
        try validate(maxBytes, timeoutMilliseconds)
        let data = try USBSerialRPC.read(connection, UKUSBRead, UInt64(timeoutMilliseconds), count: maxBytes)
        try checkAttached()
        return data
    }

    func write(_ data: Data, timeoutMilliseconds: Int) throws -> Int {
        try validate(data.count, timeoutMilliseconds)
        let input = [UInt64(UKUSBVersion), UInt64(timeoutMilliseconds)]
        var written: UInt64 = 0
        var outputCount: UInt32 = 1
        try data.withUnsafeBytes { bytes in
            try USBSerialRPC.check(IOConnectCallMethod(connection, UInt32(UKUSBWrite), input, UInt32(input.count),
                                                       bytes.baseAddress, bytes.count, &written, &outputCount, nil, nil))
        }
        try checkAttached()
        guard outputCount == 1, written <= data.count else { throw USBSerialError.invalidTransfer }
        return Int(written)
    }

    private func validate(_ count: Int, _ timeout: Int) throws {
        try checkAttached()
        guard (1...Int(UKUSBMaxTransfer)).contains(count), (1...Int(UKUSBMaxTimeout)).contains(timeout) else {
            throw USBSerialError.invalidTransfer
        }
        try Task.checkCancellation()
    }

    private func call(_ selector: Int, _ arguments: [UInt64]) throws {
        try checkAttached()
        try USBSerialRPC.call(connection, selector, arguments)
        try checkAttached()
    }

    private func checkAttached() throws {
        guard connection != 0, !detached.withLock({ $0 }) else { throw USBSerialError.detached }
    }
}

private nonisolated enum USBSerialRPC {
    static func check(_ result: kern_return_t) throws {
        if result == UKUSBNoDevice || result == UKUSBAborted ||
            result == KERN_INVALID_NAME || result == MACH_SEND_INVALID_DEST {
            throw USBSerialError.detached
        }
        guard result == KERN_SUCCESS else { throw USBSerialError.driver(result) }
    }

    static func call(_ connection: io_connect_t, _ selector: Int, _ arguments: [UInt64] = []) throws {
        let input = [UInt64(UKUSBVersion)] + arguments
        try check(IOConnectCallScalarMethod(connection, UInt32(selector), input, UInt32(input.count), nil, nil))
    }

    static func read(_ connection: io_connect_t, _ selector: Int, _ argument: UInt64? = nil,
                     count: Int) throws -> Data {
        let input = [UInt64(UKUSBVersion)] + (argument.map { [$0] } ?? [])
        var actual = count
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { bytes in
            try check(IOConnectCallMethod(connection, UInt32(selector), input, UInt32(input.count),
                                          nil, 0, nil, nil, bytes.baseAddress, &actual))
        }
        guard actual <= count else { throw USBSerialError.invalidMetadata }
        data.count = actual
        return data
    }

    static func metadata(_ connection: io_connect_t, id: UInt64) throws -> USBSerialPort {
        let size = MemoryLayout<UKUSBPortMetadata>.size
        let data = try read(connection, UKUSBMetadata, count: size)
        guard data.count == size else { throw USBSerialError.invalidMetadata }
        let fields = data.withUnsafeBytes { $0.loadUnaligned(as: UKUSBPortMetadata.self) }
        let descriptor = withUnsafeBytes(of: fields.deviceDescriptor) { Data($0) }
        guard descriptor[0] == 18, descriptor[1] == 1, fields.configurationLength >= 9 else {
            throw USBSerialError.invalidMetadata
        }
        var configuration = Data()
        while configuration.count < fields.configurationLength {
            let count = min(Int(UKUSBMaxTransfer), Int(fields.configurationLength) - configuration.count)
            let chunk = try read(connection, UKUSBConfiguration, UInt64(configuration.count), count: count)
            guard chunk.count == count else { throw USBSerialError.invalidMetadata }
            configuration.append(chunk)
        }
        return USBSerialPort(id: id, vendorID: UInt16(descriptor[8]) | UInt16(descriptor[9]) << 8,
                             productID: UInt16(descriptor[10]) | UInt16(descriptor[11]) << 8,
                             manufacturer: string(fields.manufacturer), product: string(fields.product),
                             serialNumber: string(fields.serial), locationID: fields.location,
                             address: fields.address, interfaceNumber: fields.interfaceNumber,
                             deviceDescriptor: descriptor, configurationDescriptor: configuration)
    }

    private static func string<T>(_ descriptor: T) -> String? {
        withUnsafeBytes(of: descriptor) { bytes in
            let count = Int(bytes[0])
            guard count > 2, count <= bytes.count, count.isMultiple(of: 2), bytes[1] == 3 else { return nil }
            return String(data: Data(bytes[2..<count]), encoding: .utf16LittleEndian)
        }
    }
}
#endif

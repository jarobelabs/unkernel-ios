// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Combine

struct USBSerialPort: Identifiable, Equatable, Sendable {
    let id: UInt64
    let vendorID: UInt16
    let productID: UInt16
    let manufacturer: String?
    let product: String?
    let serialNumber: String?
    let locationID: UInt32
    let address: UInt8
    let interfaceNumber: UInt8
    let deviceDescriptor: Data
    let configurationDescriptor: Data

    var bus: UInt8? { locationID == 0 ? nil : UInt8(locationID >> 24) }
}

struct USBSerialLineCoding: Equatable, Sendable {
    enum Parity: UInt8, Sendable { case none, odd, even, mark, space }
    enum StopBits: UInt8, Sendable { case one, oneAndAHalf, two }

    var baud: UInt32 = 9600
    var dataBits: UInt8 = 8
    var parity: Parity = .none
    var stopBits: StopBits = .one
}

enum USBSerialError: Error, Equatable {
    case detached
    case invalidTransfer
    case invalidMetadata
    case driver(Int32)
}

enum USBSerialStatus: Equatable, Sendable {
    case unsupported
    case activationUnknown
    case driverDisabled
    case ready
    case attached([USBSerialPort])
}

enum USBSerialEvent: Equatable, Sendable {
    case attached(USBSerialPort)
    case detached(USBSerialPort.ID)
}

nonisolated protocol USBSerialConnection: Sendable {
    func close() async
    func setLineCoding(_ coding: USBSerialLineCoding) async throws
    func setDTR(_ enabled: Bool) async throws
    func setRTS(_ enabled: Bool) async throws
    func read(maxBytes: Int, timeoutMilliseconds: Int) async throws -> Data
    func write(_ data: Data, timeoutMilliseconds: Int) async throws -> Int
}

@MainActor
protocol USBSerialTransport {
    func snapshot() async -> USBSerialStatus
    func changes() -> AsyncStream<Void>
    func open(_ id: USBSerialPort.ID) async throws -> any USBSerialConnection
    func invalidateActivationEvidence() async
}

extension USBSerialTransport {
    func invalidateActivationEvidence() async {}
}

@MainActor
final class USBSerialManager: ObservableObject {
    private let transport: any USBSerialTransport
    private var refreshGeneration = 0
    private var listeners: [UUID: AsyncStream<USBSerialEvent>.Continuation] = [:]
    @Published private(set) var status: USBSerialStatus = .unsupported
    var ports: [USBSerialPort] {
        if case let .attached(devices) = status { return devices }
        return []
    }

    init(transport: any USBSerialTransport) {
        self.transport = transport
    }

    func monitor() async {
        let changes = transport.changes()
        await refresh()
        for await _ in changes {
            await refresh()
        }
    }

    func refreshAfterForegrounding() async {
        await transport.invalidateActivationEvidence()
        await refresh()
    }

    func refresh() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        let next = await transport.snapshot()
        guard generation == refreshGeneration else { return }
        let nextPorts: [USBSerialPort]
        if case let .attached(devices) = next { nextPorts = devices } else { nextPorts = [] }
        let removed = Set(ports.map(\.id)).subtracting(nextPorts.map(\.id))
        let added = Set(nextPorts.map(\.id)).subtracting(ports.map(\.id))
        status = next
        for id in removed.sorted() { publish(.detached(id)) }
        for port in ports where added.contains(port.id) { publish(.attached(port)) }
    }

    func events() -> AsyncStream<USBSerialEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: USBSerialEvent.self)
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.listeners[id] = nil }
        }
        return stream
    }

    func open(_ id: USBSerialPort.ID) async throws -> any USBSerialConnection {
        guard ports.contains(where: { $0.id == id }) else { throw USBSerialError.detached }
        let connection = try await transport.open(id)
        guard ports.contains(where: { $0.id == id }) else {
            await connection.close()
            throw USBSerialError.detached
        }
        return connection
    }

    private func publish(_ event: USBSerialEvent) {
        for listener in listeners.values { listener.yield(event) }
    }
}

struct UnsupportedUSBSerialTransport: USBSerialTransport {
    func snapshot() async -> USBSerialStatus { .unsupported }
    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    func open(_ id: USBSerialPort.ID) async throws -> any USBSerialConnection {
        throw USBSerialError.detached
    }
}

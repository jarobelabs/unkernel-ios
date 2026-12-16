// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

final class USBSerialManagerTests: XCTestCase {
    @MainActor
    func testActivationAndHotplug() async throws {
        let transport = FakeTransport()
        let manager = USBSerialManager(transport: transport)
        var events = manager.events().makeAsyncIterator()
        for state in [USBSerialStatus.unsupported, .activationUnknown, .driverDisabled, .ready] {
            transport.status = state
            await manager.refresh()
            XCTAssertEqual(manager.status, state)
            XCTAssertTrue(manager.ports.isEmpty)
        }

        let port = USBSerialPort(id: 1, vendorID: 0x303a, productID: 0x1001,
                                 manufacturer: "Espressif", product: "USB Serial/JTAG", serialNumber: "1",
                                 locationID: 0x02100000, address: 35, interfaceNumber: 0,
                                 deviceDescriptor: Data(), configurationDescriptor: Data())
        transport.status = .attached([port])
        await manager.refresh()
        XCTAssertEqual(manager.status, .attached([port]))
        XCTAssertEqual(manager.ports.first?.bus, 2)
        let attached = await events.next()
        XCTAssertEqual(attached, .attached(port))
        _ = try await manager.open(port.id)
        XCTAssertEqual(transport.opened, [port.id])

        transport.status = .ready
        await manager.refresh()
        XCTAssertEqual(manager.status, .ready)
        XCTAssertTrue(manager.ports.isEmpty)
        let detached = await events.next()
        XCTAssertEqual(detached, .detached(port.id))
        do {
            _ = try await manager.open(port.id)
            XCTFail("A detached port should reject a new connection")
        } catch {
            XCTAssertEqual(error as? USBSerialError, .detached)
        }
    }
}

@MainActor
private final class FakeTransport: USBSerialTransport {
    var status: USBSerialStatus = .unsupported
    var opened: [USBSerialPort.ID] = []

    func snapshot() async -> USBSerialStatus { status }
    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    func open(_ id: USBSerialPort.ID) async throws -> any USBSerialConnection {
        opened.append(id)
        return FakeConnection()
    }
}

private struct FakeConnection: USBSerialConnection {
    func close() async {}
    func setLineCoding(_ coding: USBSerialLineCoding) async throws {}
    func setDTR(_ enabled: Bool) async throws {}
    func setRTS(_ enabled: Bool) async throws {}
    func read(maxBytes: Int, timeoutMilliseconds: Int) async throws -> Data { Data() }
    func write(_ data: Data, timeoutMilliseconds: Int) async throws -> Int { data.count }
}

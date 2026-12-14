// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

final class USBSerialWireTests: XCTestCase {
    private func info() -> UKDeviceInfo {
        var info = UKDeviceInfo()
        info.abiVersion = UInt32(UK_ABI_VERSION)
        info.vendorID = 0x0403
        info.productID = 0x6001
        info.chip = 4
        info.busNumber = 2
        info.address = 7
        info.interfaceNumber = 1
        info.configDescriptorLength = 3
        set(&info.manufacturer, "FTDI")
        set(&info.product, "FT232R")
        withUnsafeMutableBytes(of: &info.deviceDescriptor) { $0[0] = 18; $0[1] = 1 }
        return info
    }

    private func set<T>(_ field: inout T, _ text: String) {
        withUnsafeMutableBytes(of: &field) { $0.copyBytes(from: Array(text.utf8)) }
    }

    func testDeviceFromDriverInfo() throws {
        let id = UUID()
        let device = try XCTUnwrap(USBSerialWire.device(id: id, info: info(), configuration: Data([9, 2, 3])))
        XCTAssertEqual(device.id, id)
        XCTAssertEqual(device.hardwareID, "0403:6001")
        XCTAssertEqual(device.chip, .ftdi)
        XCTAssertEqual(device.manufacturer, "FTDI")
        XCTAssertEqual(device.product, "FT232R")
        XCTAssertNil(device.serialNumber)
        XCTAssertEqual([device.busNumber, device.address, device.interfaceNumber], [2, 7, 1])
        XCTAssertEqual(device.deviceDescriptor.count, 18)
        XCTAssertEqual(Array(device.deviceDescriptor.prefix(2)), [18, 1])
        XCTAssertEqual(device.configurationDescriptor, Data([9, 2, 3]))
    }

    func testStringWithoutTerminatorStopsAtTheFieldEnd() throws {
        var info = info()
        set(&info.serialNumber, String(repeating: "a", count: Int(UK_STRING_CAPACITY)))
        let device = try XCTUnwrap(USBSerialWire.device(id: UUID(), info: info, configuration: Data(count: 3)))
        XCTAssertEqual(device.serialNumber?.count, Int(UK_STRING_CAPACITY))
    }

    func testInconsistentDriverAnswersAreRejected() {
        var wrongVersion = info()
        wrongVersion.abiVersion += 1
        var unknownChip = info()
        unknownChip.chip = 0
        XCTAssertNil(USBSerialWire.device(id: UUID(), info: wrongVersion, configuration: Data(count: 3)))
        XCTAssertNil(USBSerialWire.device(id: UUID(), info: unknownChip, configuration: Data(count: 3)))
        XCTAssertNil(USBSerialWire.device(id: UUID(), info: info(), configuration: Data(count: 2)))
    }

    func testLineCoding() {
        let wire = USBSerialWire.lineCoding(USBLineCoding(baudRate: 9600, dataBits: 7, parity: .even, stopBits: .two))
        XCTAssertEqual(wire.baudRate, 9600)
        XCTAssertEqual([wire.dataBits, wire.parity, wire.stopBits], [7, 2, 2])
    }

    func testControlLinesChangeOnlyTheLinesGiven() throws {
        XCTAssertNil(USBSerialWire.controlLines(dtr: nil, rts: nil))
        let cases: [(Bool?, Bool?, UInt8, UInt8)] = [
            (true, nil, 1, 1), (false, nil, 1, 0), (nil, true, 2, 2), (nil, false, 2, 0),
            (true, true, 3, 3), (false, true, 3, 2), (true, false, 3, 1), (false, false, 3, 0),
        ]
        for (dtr, rts, mask, value) in cases {
            let lines = try XCTUnwrap(USBSerialWire.controlLines(dtr: dtr, rts: rts))
            XCTAssertEqual(lines.mask, mask)
            XCTAssertEqual(lines.value, value)
        }
    }

    func testReadPayload() {
        XCTAssertEqual(USBSerialWire.readPayload(Data([2, 0, 0, 0, 7, 8, 9])), Data([7, 8]))
        XCTAssertEqual(USBSerialWire.readPayload(Data([0, 0, 0, 0])), Data())
        XCTAssertNil(USBSerialWire.readPayload(Data([3, 0, 0, 0, 7, 8])))
        XCTAssertNil(USBSerialWire.readPayload(Data([0xFF, 0xFF, 0xFF, 0xFF])))
        XCTAssertNil(USBSerialWire.readPayload(Data([1, 0])))
    }

    func testErrorMapping() {
        func code(_ value: UInt32) -> Int32 { Int32(bitPattern: value) }
        XCTAssertNil(USBSerialWire.error(for: 0))
        for gone: UInt32 in [0xE000_02C0, 0xE000_02D9, 0xE000_02ED, 0x1000_0003] {
            XCTAssertEqual(USBSerialWire.error(for: code(gone)), .detached)
        }
        XCTAssertEqual(USBSerialWire.error(for: code(0xE000_02EB)), .closed)
        XCTAssertEqual(USBSerialWire.error(for: code(0xE000_02CD)), .closed)
        XCTAssertEqual(USBSerialWire.error(for: code(0xE000_02C5)), .busy)
        XCTAssertEqual(USBSerialWire.error(for: code(0xE000_02C2)), .invalidArgument)
        XCTAssertEqual(USBSerialWire.error(for: code(0xE000_02BC)), .driver(code(0xE000_02BC)))
    }
}

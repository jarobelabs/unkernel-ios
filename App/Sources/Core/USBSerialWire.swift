// SPDX-License-Identifier: GPL-2.0-or-later
//
// Conversion between Swift values and the driver's structures
// (Driver/Shared/UnkernelUSBABI.h, imported through the bridging header).

import Foundation

nonisolated enum USBSerialWire {
    /// nil if the driver speaks another ABI version or the answer is not
    /// consistent with itself.
    static func device(id: UUID, info: UKDeviceInfo, configuration: Data) -> USBSerialDevice? {
        guard info.abiVersion == UInt32(UK_ABI_VERSION),
              let chip = USBChip(rawValue: info.chip),
              configuration.count == Int(info.configDescriptorLength) else { return nil }
        return USBSerialDevice(
            id: id,
            vendorID: info.vendorID,
            productID: info.productID,
            chip: chip,
            manufacturer: string(info.manufacturer),
            product: string(info.product),
            serialNumber: string(info.serialNumber),
            busNumber: info.busNumber,
            address: info.address,
            interfaceNumber: info.interfaceNumber,
            deviceDescriptor: withUnsafeBytes(of: info.deviceDescriptor) { Data($0) },
            configurationDescriptor: configuration
        )
    }

    /// A fixed C char array as a String: up to the first NUL, or all of it.
    private static func string<T>(_ field: T) -> String? {
        let text = withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return text.isEmpty ? nil : text
    }

    static func lineCoding(_ coding: USBLineCoding) -> UKLineCoding {
        UKLineCoding(baudRate: coding.baudRate, dataBits: coding.dataBits,
                     parity: coding.parity.rawValue, stopBits: coding.stopBits.rawValue, reserved: 0)
    }

    /// The {mask, value} pair that changes only the lines given. nil = neither.
    static func controlLines(dtr: Bool?, rts: Bool?) -> (mask: UInt8, value: UInt8)? {
        let dtrBit = UInt8(UKControlLineDTR.rawValue)
        let rtsBit = UInt8(UKControlLineRTS.rawValue)
        var mask: UInt8 = 0
        var value: UInt8 = 0
        if let dtr {
            mask |= dtrBit
            if dtr { value |= dtrBit }
        }
        if let rts {
            mask |= rtsBit
            if rts { value |= rtsBit }
        }
        return mask == 0 ? nil : (mask, value)
    }

    /// The bytes of a UKReadResult: a count, then that many bytes. nil if the
    /// count does not fit in what arrived.
    static func readPayload(_ result: Data) -> Data? {
        let header = MemoryLayout<UInt32>.size
        guard result.count >= header else { return nil }
        let count = result.prefix(header).reversed().reduce(0) { $0 << 8 | Int($1) }
        guard count <= result.count - header else { return nil }
        return Data(result.dropFirst(header).prefix(count))
    }

    /// An IOReturn (IOKit/IOReturn.h, whose macros Swift does not import) or
    /// mach error as an app error; nil for success.
    static func error(for code: Int32) -> USBSerialError? {
        if code == 0 { return nil }
        switch UInt32(bitPattern: code) {
        case 0xE000_02C0, 0xE000_02D9, 0xE000_02ED, // no device, not attached, not responding
             0x1000_0003:                           // MACH_SEND_INVALID_DEST: the driver is gone
            return .detached
        case 0xE000_02CD, 0xE000_02EB:              // not open, aborted
            return .closed
        case 0xE000_02C5, 0xE000_02D5:              // exclusive access, busy
            return .busy
        case 0xE000_02C2, 0xE000_02C7:              // bad argument, unsupported
            return .invalidArgument
        default:
            return .driver(code)
        }
    }
}

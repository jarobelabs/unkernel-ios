// SPDX-License-Identifier: GPL-2.0-or-later

#if UK_DRIVERKIT && !targetEnvironment(simulator)
import Foundation
import Synchronization

/// Replies to async calls arrive here. A C callback cannot capture anything, so
/// the reference value is the registry's token.
private nonisolated let replies = USBCompletionRegistry()

private nonisolated let driverReplied: IOAsyncCallback1 = { reference, result, _ in
    replies.complete(UInt(bitPattern: reference), error: USBSerialWire.error(for: result))
}

/// One user client connection to the driver (UnkernelUSBUserClient).
nonisolated final class IOKitUSBSerialChannel: USBSerialChannel, @unchecked Sendable {
    private struct State {
        var connection: io_connect_t = 0
        var replyPort: IONotificationPortRef?
    }

    // @unchecked: all mutable state, raw pointer included, is behind this lock.
    private let lock = NSLock()
    private var state = State()
    private var owner: Int { ObjectIdentifier(self).hashValue }

    init(service: io_service_t) throws {
        var connection: io_connect_t = 0
        let result = IOServiceOpen(service, mach_task_self_, 0, &connection)
        if let error = USBSerialWire.error(for: result) { throw error }
        guard let replyPort = IONotificationPortCreate(kIOMainPortDefault) else {
            IOServiceClose(connection)
            throw USBSerialError.driver(0)
        }
        IONotificationPortSetDispatchQueue(replyPort, DispatchQueue(label: "dev.jarobe.unkernel.usb.replies"))
        state = State(connection: connection, replyPort: replyPort)
    }

    deinit {
        invalidate()
    }

    func info() throws -> UKDeviceInfo {
        var info = UKDeviceInfo()
        var size = MemoryLayout<UKDeviceInfo>.size
        let connection = try connection()
        try check(IOConnectCallStructMethod(connection, selector(UKSelectorGetInfo), nil, 0, &info, &size))
        guard size == MemoryLayout<UKDeviceInfo>.size else { throw USBSerialError.invalidArgument }
        return info
    }

    func configurationDescriptor() throws -> Data {
        try output(UKSelectorGetConfigDescriptor, capacity: Int(UK_MAX_CONFIG_DESCRIPTOR))
    }

    func open() throws {
        try call(UKSelectorOpen)
    }

    func close() {
        try? call(UKSelectorClose)
    }

    func invalidate() {
        let old = lock.withLock {
            let old = state
            state = State()
            return old
        }
        if old.connection != 0 { IOServiceClose(old.connection) }
        if let port = old.replyPort { IONotificationPortDestroy(port) }
        replies.failAll(owner: owner, error: .closed)
    }

    func setLineCoding(_ coding: USBLineCoding) throws {
        var wire = USBSerialWire.lineCoding(coding)
        let connection = try connection()
        try check(IOConnectCallStructMethod(connection, selector(UKSelectorSetLineCoding),
                                            &wire, MemoryLayout<UKLineCoding>.size, nil, nil))
    }

    func setControlLines(mask: UInt8, value: UInt8) throws {
        var scalars = [UInt64(mask), UInt64(value)]
        let connection = try connection()
        try check(IOConnectCallScalarMethod(connection, selector(UKSelectorSetControlLines),
                                            &scalars, 2, nil, nil))
    }

    func read() throws -> Data {
        let result = try output(UKSelectorRead, capacity: MemoryLayout<UKReadResult>.size)
        guard let payload = USBSerialWire.readPayload(result) else { throw USBSerialError.invalidArgument }
        return payload
    }

    func waitForData(_ completion: @escaping @Sendable (USBSerialError?) -> Void) throws {
        try callAsync(UKSelectorWaitForData, input: Data(), completion: completion)
    }

    func write(_ data: Data, completion: @escaping @Sendable (USBSerialError?) -> Void) throws {
        try callAsync(UKSelectorWrite, input: data, completion: completion)
    }

    // MARK: Calls

    private func connection() throws -> io_connect_t {
        let connection = lock.withLock { state.connection }
        guard connection != 0 else { throw USBSerialError.closed }
        return connection
    }

    private func selector(_ selector: UKSelector) -> UInt32 {
        UInt32(selector.rawValue)
    }

    private func check(_ result: kern_return_t) throws {
        if let error = USBSerialWire.error(for: result) { throw error }
    }

    private func call(_ method: UKSelector) throws {
        let connection = try connection()
        try check(IOConnectCallScalarMethod(connection, selector(method), nil, 0, nil, nil))
    }

    private func output(_ method: UKSelector, capacity: Int) throws -> Data {
        var buffer = Data(count: capacity)
        var size = capacity
        let connection = try connection()
        let result = buffer.withUnsafeMutableBytes { bytes in
            IOConnectCallStructMethod(connection, selector(method), nil, 0, bytes.baseAddress, &size)
        }
        try check(result)
        guard size <= capacity else { throw USBSerialError.invalidArgument }
        return buffer.prefix(size)
    }

    private func callAsync(_ method: UKSelector, input: Data,
                           completion: @escaping @Sendable (USBSerialError?) -> Void) throws {
        let (connection, wakePort) = try lock.withLock {
            guard state.connection != 0, let port = state.replyPort else { throw USBSerialError.closed }
            return (state.connection, IONotificationPortGetMachPort(port))
        }
        let token = replies.add(owner: owner, completion)
        var reference = [UInt64](repeating: 0, count: Int(kIOAsyncCalloutCount))
        reference[Int(kIOAsyncCalloutFuncIndex)] = UInt64(UInt(bitPattern: unsafeBitCast(driverReplied, to: Int.self)))
        reference[Int(kIOAsyncCalloutRefconIndex)] = UInt64(token)
        let result = input.withUnsafeBytes { bytes in
            IOConnectCallAsyncStructMethod(connection, selector(method), wakePort,
                                           &reference, UInt32(kIOAsyncCalloutCount),
                                           bytes.baseAddress, bytes.count, nil, nil)
        }
        if let error = USBSerialWire.error(for: result) {
            replies.remove(token)
            throw error
        }
    }
}
#endif

// SPDX-License-Identifier: GPL-2.0-or-later
//
// Stand-ins for the driver: a transport and one user client connection.

import XCTest

func makeUSBDevice(id: UUID = UUID(), product: String? = "CP2102") -> USBSerialDevice {
    USBSerialDevice(id: id, vendorID: 0x10C4, productID: 0xEA60, chip: .cp210x,
                    manufacturer: "Silicon Labs", product: product, serialNumber: "0001",
                    busNumber: 1, address: 2, interfaceNumber: 0,
                    deviceDescriptor: Data(count: 18), configurationDescriptor: Data(count: 32))
}

/// Lets other tasks run until `condition` holds.
func waitUntil(_ condition: () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
    for _ in 0..<2000 {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(1))
    }
    XCTFail("condition never held", file: file, line: line)
}

final class FakeUSBChannel: USBSerialChannel, @unchecked Sendable {
    typealias Completion = @Sendable (USBSerialError?) -> Void

    private struct State {
        var log: [String] = []
        var received = Data()
        var written: [Data] = []
        var waits: [Completion] = []
        var writes: [Completion] = []
        var waitCount = 0
        var failure: USBSerialError?
    }

    // @unchecked: all state is behind this lock.
    private let lock = NSLock()
    private var state = State()

    private func with<T>(_ body: (inout State) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&state)
    }

    var log: [String] { with { $0.log } }
    var written: [Data] { with { $0.written } }
    var waitCount: Int { with { $0.waitCount } }
    var isWaiting: Bool { with { !$0.waits.isEmpty } }
    var isWriting: Bool { with { !$0.writes.isEmpty } }

    /// Every later call throws this.
    func fail(with error: USBSerialError) { with { $0.failure = error } }

    private func record(_ entry: String) throws {
        let failure = with { state in
            state.log.append(entry)
            return state.failure
        }
        if let failure { throw failure }
    }

    func open() throws { try record("open") }
    func close() { try? record("close") }

    func invalidate() {
        try? record("invalidate")
        let pending = with { state in
            let all = state.waits + state.writes
            state.waits = []
            state.writes = []
            return all
        }
        for completion in pending { completion(.closed) }
    }

    func setLineCoding(_ coding: USBLineCoding) throws {
        try record("coding \(coding.baudRate)")
    }

    func setControlLines(mask: UInt8, value: UInt8) throws {
        try record("lines \(mask) \(value)")
    }

    func read() throws -> Data {
        try record("read")
        return with { state in
            let data = state.received
            state.received = Data()
            return data
        }
    }

    func waitForData(_ completion: @escaping Completion) throws {
        try record("wait")
        with {
            $0.waitCount += 1
            $0.waits.append(completion)
        }
    }

    func write(_ data: Data, completion: @escaping Completion) throws {
        try record("write \(data.count)")
        with {
            $0.written.append(data)
            $0.writes.append(completion)
        }
    }

    func receive(_ data: Data) {
        let completion = with { state in
            state.received.append(data)
            return state.waits.isEmpty ? nil : state.waits.removeFirst()
        }
        completion?(nil)
    }

    func finishWrite(_ error: USBSerialError? = nil) {
        with { $0.writes.isEmpty ? nil : $0.writes.removeFirst() }?(error)
    }

    /// The waits and writes still pending, taken so a test can complete them late.
    func takePending() -> [Completion] {
        with { state in
            let all = state.waits + state.writes
            state.waits = []
            state.writes = []
            return all
        }
    }
}

@MainActor
final class FakeUSBTransport: USBSerialTransport {
    var snapshot = USBSerialSnapshot(activation: .unknown)
    private(set) var channels: [FakeUSBChannel] = []
    /// Runs while a port is being opened.
    var duringOpen: (() -> Void)?
    private var onChange: (@MainActor () -> Void)?

    func start(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
    }

    func report(_ activation: USBDriverActivation, _ devices: [USBSerialDevice] = []) {
        snapshot = USBSerialSnapshot(activation: activation, devices: devices)
        onChange?()
    }

    func open(_ id: UUID) async throws -> any USBSerialPort {
        duringOpen?()
        let channel = FakeUSBChannel()
        channels.append(channel)
        return USBSerialDriverPort(deviceID: id, channel: channel)
    }
}

// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

final class USBSerialDriverPortTests: XCTestCase {
    private let channel = FakeUSBChannel()
    private lazy var port = USBSerialDriverPort(deviceID: UUID(), channel: channel)

    private func assertThrows<T: Sendable>(_ expected: USBSerialError, _ work: () async throws -> T,
                                           file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await work()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? USBSerialError, expected, file: file, line: line)
        }
    }

    private func startRead(_ max: Int = 64) async -> Task<Data, any Error> {
        let port = port
        let task = Task { try await port.read(maxLength: max) }
        await waitUntil { channel.isWaiting }
        return task
    }

    private func startWrite(_ data: Data) async -> Task<Void, any Error> {
        let port = port
        let task = Task { try await port.write(data) }
        await waitUntil { channel.isWriting }
        return task
    }

    func testReadWaitsForDataAndKeepsTheRest() async throws {
        let read = await startRead(3)
        channel.receive(Data([1, 2, 3, 4, 5]))
        let first = try await read.value
        let second = try await port.read(maxLength: 3)
        XCTAssertEqual(first, Data([1, 2, 3]))
        XCTAssertEqual(second, Data([4, 5]))
        XCTAssertEqual(channel.waitCount, 1)
    }

    func testReadNeedsAPositiveLength() async {
        await assertThrows(.invalidArgument) { try await port.read(maxLength: 0) }
    }

    func testOneReaderAtATime() async throws {
        let read = await startRead()
        await assertThrows(.busy) { try await port.read(maxLength: 1) }
        channel.receive(Data([9]))
        let value = try await read.value
        XCTAssertEqual(value, Data([9]))
    }

    func testCancelledReadLeavesTheDriverWaitForTheNextRead() async throws {
        let cancelled = await startRead()
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let port = port
        let next = Task { try await port.read(maxLength: 8) }
        await waitUntil { channel.log.filter { $0 == "read" }.count >= 2 }
        channel.receive(Data([7]))
        let value = try await next.value
        XCTAssertEqual(value, Data([7]))
        XCTAssertEqual(channel.waitCount, 1)
    }

    func testDriverErrorEndsTheRead() async {
        let read = await startRead()
        for completion in channel.takePending() { completion(.detached) }
        await assertThrows(.detached) { try await read.value }
    }

    func testAFailingChannelFailsTheRead() async {
        channel.fail(with: .driver(5))
        await assertThrows(.driver(5)) { try await port.read(maxLength: 1) }
    }

    func testWriteSendsChunksInOrder() async throws {
        let bytes = Data((0..<10_000).map { UInt8(truncatingIfNeeded: $0) })
        let write = await startWrite(bytes)
        for count in 1...3 {
            await waitUntil { channel.written.count == count && channel.isWriting }
            channel.finishWrite()
        }
        try await write.value
        XCTAssertEqual(channel.written.map(\.count), [4096, 4096, 1808])
        XCTAssertEqual(channel.written.reduce(Data(), +), bytes)
    }

    func testEmptyWriteSendsNothing() async throws {
        try await port.write(Data())
        XCTAssertTrue(channel.written.isEmpty)
    }

    func testOneWriterAtATimeAndErrorsStopTheWrite() async {
        let write = await startWrite(Data(count: 5000))
        await assertThrows(.busy) { try await port.write(Data([1])) }
        channel.finishWrite(.driver(3))
        await assertThrows(.driver(3)) { try await write.value }
        XCTAssertEqual(channel.written.count, 1)
    }

    func testDetachResolvesPendingReadAndWriteOnce() async {
        let read = await startRead()
        let write = await startWrite(Data([1]))
        let late = channel.takePending()
        XCTAssertEqual(late.count, 2)
        await port.detach()
        await assertThrows(.detached) { try await read.value }
        await assertThrows(.detached) { try await write.value }
        // Driver replies that arrive afterwards find nothing to resume (a
        // second resume would trap).
        for completion in late { completion(nil) }
        for completion in late { completion(.closed) }
        await port.detach()
        XCTAssertEqual(channel.log.filter { $0 == "invalidate" }.count, 1)
    }

    func testDetachWithRepliesFromInvalidate() async {
        let read = await startRead()
        let write = await startWrite(Data([1]))
        await port.detach()
        await assertThrows(.detached) { try await read.value }
        await assertThrows(.detached) { try await write.value }
    }

    func testCallsAfterDetachThrow() async {
        await port.detach()
        await assertThrows(.detached) { try await port.read(maxLength: 1) }
        await assertThrows(.detached) { try await port.write(Data([1])) }
        await assertThrows(.detached) { try await port.setLineCoding(USBLineCoding(baudRate: 9600)) }
        await assertThrows(.detached) { try await port.setControlLines(dtr: true, rts: nil) }
    }

    func testCloseResolvesPendingCallsAndClosesTheDriverPort() async {
        let read = await startRead()
        await port.close()
        await assertThrows(.closed) { try await read.value }
        await port.close()
        await port.detach()
        XCTAssertEqual(channel.log.filter { $0 == "close" }.count, 1)
        XCTAssertEqual(channel.log.filter { $0 == "invalidate" }.count, 1)
        await assertThrows(.detached) { try await port.write(Data([1])) }
    }

    func testLineCodingAndControlLinesReachTheDriver() async throws {
        try await port.setLineCoding(USBLineCoding(baudRate: 115_200))
        try await port.setControlLines(dtr: true, rts: false)
        try await port.setControlLines(dtr: nil, rts: nil)
        XCTAssertEqual(channel.log, ["coding 115200", "lines 3 1"])
    }
}

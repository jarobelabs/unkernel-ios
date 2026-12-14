// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// The calls one driver connection offers. The calls are synchronous; the two
/// that take a completion run it exactly once if they do not throw, unless the
/// connection is invalidated first, in which case it runs with an error.
nonisolated protocol USBSerialChannel: Sendable {
    func open() throws
    func close()
    /// Drops the connection. Pending completions run.
    func invalidate()
    func setLineCoding(_ coding: USBLineCoding) throws
    func setControlLines(mask: UInt8, value: UInt8) throws
    /// Whatever is buffered now; may be empty.
    func read() throws -> Data
    func waitForData(_ completion: @escaping @Sendable (USBSerialError?) -> Void) throws
    func write(_ data: Data, completion: @escaping @Sendable (USBSerialError?) -> Void) throws
}

/// The async port over a channel. Every suspended call is resumed exactly once,
/// whether by the driver, cancellation, close or detach.
actor USBSerialDriverPort: USBSerialPort {
    private enum State {
        case open, closed, detached
    }

    nonisolated let deviceID: UUID
    private let channel: any USBSerialChannel
    private var state = State.open
    /// Bytes received but not yet asked for.
    private var buffered = Data()
    private var reader: (token: Int, continuation: CheckedContinuation<Void, any Error>)?
    private var writer: CheckedContinuation<Void, any Error>?
    private var isReading = false
    private var isWriting = false
    /// The driver holds one wait at a time; a cancelled read leaves it armed
    /// for the next one.
    private var isWaitArmed = false
    private var lastToken = 0

    /// The channel must already be open.
    init(deviceID: UUID, channel: any USBSerialChannel) {
        self.deviceID = deviceID
        self.channel = channel
    }

    func setLineCoding(_ coding: USBLineCoding) throws {
        try checkOpen()
        try channel.setLineCoding(coding)
    }

    func setControlLines(dtr: Bool?, rts: Bool?) throws {
        try checkOpen()
        guard let lines = USBSerialWire.controlLines(dtr: dtr, rts: rts) else { return }
        try channel.setControlLines(mask: lines.mask, value: lines.value)
    }

    func read(maxLength: Int) async throws -> Data {
        try checkOpen()
        guard maxLength > 0 else { throw USBSerialError.invalidArgument }
        guard !isReading else { throw USBSerialError.busy }
        isReading = true
        defer { isReading = false }
        while true {
            try checkOpen()
            if buffered.isEmpty { buffered = try channel.read() }
            if !buffered.isEmpty {
                let chunk = Data(buffered.prefix(maxLength))
                buffered = Data(buffered.dropFirst(chunk.count))
                return chunk
            }
            try await waitForData()
        }
    }

    func write(_ data: Data) async throws {
        try checkOpen()
        guard !isWriting else { throw USBSerialError.busy }
        isWriting = true
        defer { isWriting = false }
        var rest = data[...]
        while !rest.isEmpty {
            try Task.checkCancellation()
            try checkOpen()
            let chunk = Data(rest.prefix(Int(UK_MAX_WRITE)))
            rest = rest.dropFirst(chunk.count)
            try await send(chunk)
        }
    }

    func close() {
        guard state == .open else { return }
        state = .closed
        failPending(.closed)
        channel.close()
        channel.invalidate()
    }

    func detach() {
        guard state != .detached else { return }
        let wasOpen = state == .open
        state = .detached
        failPending(.detached)
        if wasOpen { channel.invalidate() }
    }

    // MARK: Suspended calls

    private func checkOpen() throws {
        switch state {
        case .open: return
        case .closed: throw USBSerialError.closed
        case .detached: throw USBSerialError.detached
        }
    }

    private func failPending(_ error: USBSerialError) {
        finishRead(.failure(error))
        finishWrite(.failure(error))
    }

    private func finishRead(_ result: Result<Void, any Error>) {
        let pending = reader
        reader = nil
        pending?.continuation.resume(with: result)
    }

    private func finishWrite(_ result: Result<Void, any Error>) {
        let pending = writer
        writer = nil
        pending?.resume(with: result)
    }

    private func waitForData() async throws {
        lastToken += 1
        let token = lastToken
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                reader = (token, continuation)
                armWait()
            }
        } onCancel: {
            Task { await self.cancelRead(token) }
        }
    }

    private func armWait() {
        guard !isWaitArmed else { return }
        do {
            try channel.waitForData { [weak self] error in
                Task { await self?.dataArrived(error) }
            }
            isWaitArmed = true
        } catch {
            finishRead(.failure(error))
        }
    }

    private func dataArrived(_ error: USBSerialError?) {
        isWaitArmed = false
        finishRead(error.map { .failure($0) } ?? .success(()))
    }

    private func cancelRead(_ token: Int) {
        guard reader?.token == token else { return }
        finishRead(.failure(CancellationError()))
    }

    private func send(_ chunk: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            writer = continuation
            do {
                try channel.write(chunk) { [weak self] error in
                    Task { await self?.writeFinished(error) }
                }
            } catch {
                finishWrite(.failure(error))
            }
        }
    }

    private func writeFinished(_ error: USBSerialError?) {
        finishWrite(error.map { .failure($0) } ?? .success(()))
    }
}

// SPDX-License-Identifier: GPL-2.0-or-later

import Synchronization

/// Completions of async driver calls, each run exactly once: by the driver's
/// reply, or with an error when its connection is dropped. The driver reply is
/// identified by a number, not a pointer, so a late one finds nothing.
nonisolated final class USBCompletionRegistry: Sendable {
    typealias Completion = @Sendable (USBSerialError?) -> Void

    private struct State {
        var last: UInt = 0
        var pending: [UInt: (owner: Int, completion: Completion)] = [:]
    }

    private let state = Mutex(State())

    var count: Int { state.withLock { $0.pending.count } }

    /// Returns a token, never 0.
    func add(owner: Int, _ completion: @escaping Completion) -> UInt {
        state.withLock {
            $0.last += 1
            $0.pending[$0.last] = (owner, completion)
            return $0.last
        }
    }

    /// Forgets a call that was never sent, without running it.
    func remove(_ token: UInt) {
        state.withLock { $0.pending[token] = nil }
    }

    func complete(_ token: UInt, error: USBSerialError?) {
        let entry = state.withLock { $0.pending.removeValue(forKey: token) }
        entry?.completion(error)
    }

    func failAll(owner: Int, error: USBSerialError) {
        let entries = state.withLock { state in
            let mine = state.pending.filter { $0.value.owner == owner }
            for token in mine.keys { state.pending[token] = nil }
            return mine.values.map(\.completion)
        }
        for completion in entries { completion(error) }
    }
}

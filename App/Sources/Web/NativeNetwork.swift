// SPDX-License-Identifier: GPL-2.0-or-later

import Darwin
import Foundation
import Network
import Observation
import os

/// The native half of the guest's network (web/src/nativenet.ts): one
/// Network.framework TCP connection per guest connection, plus DNS lookups
/// with getaddrinfo. The guest runs its own TCP/IP stack in the page; this
/// only carries stream bytes, so the guest gets real addresses, real
/// half-close and whatever the device can reach. IPv4 only, like the SDK.
///
/// Everything runs on the main queue: the bytes cross the WKWebView bridge
/// (main thread) anyway, and NWConnection does its I/O off-thread.
@Observable
final class NativeNetwork {
    static let maxConnections = 128
    static let maxOutstandingBytes = 512 * 1024 // the guest TCP window is 256 KiB
    static let connectTimeout: TimeInterval = 20
    static let receiveChunk = 64 * 1024

    struct Stats: Equatable {
        var opened = 0
        var active = 0
        var failed = 0
        var lookups = 0
        var bytesIn = 0
        var bytesOut = 0
    }

    private(set) var stats = Stats()

    /// Delivers an event to the page: window.UKNet.event(id, kind, payload).
    @ObservationIgnored var sendEvent: ((_ id: Int, _ kind: String, _ payload: (any Sendable)?) -> Void)?
    /// Delivers a lookup result: window.UKNet.resolved(req, addresses, code).
    @ObservationIgnored var sendLookup: ((_ req: Int, _ addresses: [String]?, _ code: String?) -> Void)?

    @ObservationIgnored private var connections: [Int: Connection] = [:]
    /// Bumped on reset(): callbacks from an older page generation are ignored.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let log = Logger(subsystem: "dev.jarobe.unkernel", category: "net")

    private final class Connection {
        let id: Int
        let nw: NWConnection
        var outstanding = 0
        var paused = false
        var receiving = false
        var ready = false
        var localEnded = false
        var remoteEnded = false
        var timeout: DispatchWorkItem?

        init(id: Int, nw: NWConnection) {
            self.id = id
            self.nw = nw
        }
    }

    // MARK: - Page messages

    /// A {type: "net", op, ...} message from the page.
    func handle(_ message: [String: Any]) {
        guard let op = message["op"] as? String else { return }
        let id = (message["id"] as? NSNumber)?.intValue ?? -1
        switch op {
        case "connect":
            connect(id: id, host: message["host"] as? String ?? "", port: (message["port"] as? NSNumber)?.intValue ?? 0)
        case "write":
            guard let text = message["data"] as? String, let data = Data(base64Encoded: text) else { return }
            write(id: id, data: data)
        case "end":
            end(id: id)
        case "close":
            close(id: id)
        case "pause":
            connections[id]?.paused = true
        case "resume":
            if let c = connections[id] {
                c.paused = false
                receiveNext(c)
            }
        case "lookup":
            lookup(req: (message["req"] as? NSNumber)?.intValue ?? -1, name: message["name"] as? String ?? "")
        default:
            break
        }
    }

    /// Drops every connection without telling the page (it is going away: reload, restart, crash).
    func reset() {
        generation += 1
        for c in connections.values {
            c.timeout?.cancel()
            c.nw.stateUpdateHandler = nil
            c.nw.cancel()
        }
        connections.removeAll()
        stats.active = 0
    }

    // MARK: - Connections

    private func connect(id: Int, host: String, port: Int) {
        guard id >= 0, connections[id] == nil else { return }
        guard connections.count < Self.maxConnections else {
            stats.failed += 1
            sendEvent?(id, "close", "EMFILE: too many connections")
            return
        }
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port > 0, port < 65536,
              IPv4Address(host) != nil || !host.isEmpty
        else {
            stats.failed += 1
            sendEvent?(id, "close", "EINVAL: bad address \(host):\(port)")
            return
        }

        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(Self.connectTimeout)
        tcp.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcp)
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        let nw = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        let c = Connection(id: id, nw: nw)
        connections[id] = c
        stats.opened += 1
        stats.active = connections.count

        let gen = generation
        nw.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, self.generation == gen, self.connections[id] === c else { return }
                switch state {
                case .ready:
                    guard !c.ready else { return }
                    c.ready = true
                    c.timeout?.cancel()
                    self.sendEvent?(id, "connect", nil)
                    self.receiveNext(c)
                case let .waiting(error), let .failed(error):
                    // .waiting is NWConnection retrying (refused, unreachable): to the guest that is a failure.
                    self.fail(c, Self.describe(error))
                default:
                    break
                }
            }
        }
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.generation == gen, self.connections[id] === c, !c.ready else { return }
            self.fail(c, "ETIMEDOUT: connect timed out")
        }
        c.timeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.connectTimeout, execute: timeout)
        nw.start(queue: .main)
    }

    private func write(id: Int, data: Data) {
        guard let c = connections[id], !c.localEnded else { return }
        let n = data.count
        c.outstanding += n
        guard c.outstanding <= Self.maxOutstandingBytes else {
            fail(c, "ENOBUFS: send buffer full")
            return
        }
        stats.bytesOut += n
        let gen = generation
        c.nw.send(content: data, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self, self.generation == gen, self.connections[id] === c else { return }
                c.outstanding -= n
                if let error {
                    self.fail(c, Self.describe(error))
                } else {
                    self.sendEvent?(id, "sent", n)
                }
            }
        })
    }

    /// The guest half-closed: send FIN, keep receiving.
    private func end(id: Int) {
        guard let c = connections[id], !c.localEnded else { return }
        c.localEnded = true
        let gen = generation
        c.nw.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self, self.generation == gen, self.connections[id] === c else { return }
                if let error {
                    self.fail(c, Self.describe(error))
                } else if c.remoteEnded {
                    self.finish(c, nil)
                }
            }
        })
    }

    /// The guest aborted the connection: no events follow.
    private func close(id: Int) {
        guard let c = connections.removeValue(forKey: id) else { return }
        c.timeout?.cancel()
        c.nw.stateUpdateHandler = nil
        c.nw.cancel()
        stats.active = connections.count
    }

    private func receiveNext(_ c: Connection) {
        guard c.ready, !c.paused, !c.receiving, !c.remoteEnded, connections[c.id] === c else { return }
        c.receiving = true
        let gen = generation
        c.nw.receive(minimumIncompleteLength: 1, maximumLength: Self.receiveChunk) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self, self.generation == gen, self.connections[c.id] === c else { return }
                c.receiving = false
                if let data, !data.isEmpty {
                    self.stats.bytesIn += data.count
                    self.sendEvent?(c.id, "data", data.base64EncodedString())
                }
                if let error {
                    self.fail(c, Self.describe(error))
                } else if isComplete {
                    c.remoteEnded = true
                    self.sendEvent?(c.id, "end", nil)
                    if c.localEnded { self.finish(c, nil) }
                } else {
                    self.receiveNext(c)
                }
            }
        }
    }

    private func fail(_ c: Connection, _ message: String) {
        stats.failed += 1
        log.debug("connection \(c.id) failed: \(message, privacy: .public)")
        finish(c, message)
    }

    /// Ends the connection and tells the page (close event, nil for clean).
    private func finish(_ c: Connection, _ error: String?) {
        guard connections.removeValue(forKey: c.id) != nil else { return }
        c.timeout?.cancel()
        c.nw.stateUpdateHandler = nil
        c.nw.cancel()
        stats.active = connections.count
        sendEvent?(c.id, "close", error)
    }

    // MARK: - DNS

    private func lookup(req: Int, name: String) {
        stats.lookups += 1
        let gen = generation
        Task.detached(priority: .userInitiated) {
            let result = DNSResolver.resolveIPv4(name)
            await MainActor.run { [weak self] in
                guard let self, self.generation == gen else { return }
                self.sendLookup?(req, result.addresses, result.code)
            }
        }
    }

    nonisolated static func describe(_ error: NWError) -> String {
        switch error {
        case let .posix(code):
            return "\(code): \(String(cString: strerror(code.rawValue)))"
        case let .dns(code):
            return "ENOTFOUND: DNS error \(code)"
        case let .tls(status):
            return "EPROTO: TLS \(status)"
        @unknown default:
            return "EIO: \(error.localizedDescription)"
        }
    }
}

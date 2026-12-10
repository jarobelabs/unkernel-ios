// SPDX-License-Identifier: GPL-2.0-or-later

import Darwin
import Foundation
import Network

/// IPv4 name resolution for the guest's DNS (NativeNetwork's lookup op).
/// Blocking: call off the main thread.
enum DNSResolver {
    /// getaddrinfo(AF_INET): IPv4 dotted quads, or an error code ("ENOTFOUND" for a name that does not exist).
    nonisolated static func resolveIPv4(_ name: String) -> (addresses: [String]?, code: String?) {
        let trimmed = name.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !trimmed.isEmpty, trimmed.count <= 253 else { return (nil, "ENOTFOUND") }
        if IPv4Address(trimmed) != nil { return ([trimmed], nil) }
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        let rc = getaddrinfo(trimmed, nil, &hints, &list)
        defer { if list != nil { freeaddrinfo(list) } }
        guard rc == 0 else {
            switch rc {
            case EAI_NONAME, EAI_NODATA: return (nil, "ENOTFOUND")
            default: return (nil, "EAI_AGAIN")
            }
        }
        var out: [String] = []
        var node = list
        while let info = node?.pointee {
            if info.ai_family == AF_INET, let sa = info.ai_addr {
                let addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                var copy = addr
                if inet_ntop(AF_INET, &copy, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                    let s = String(cString: buf)
                    if !out.contains(s) { out.append(s) }
                }
            }
            node = info.ai_next
        }
        return out.isEmpty ? (nil, "ENOTFOUND") : (out, nil)
    }

}

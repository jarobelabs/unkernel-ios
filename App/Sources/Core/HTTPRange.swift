// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// A single-range `Range: bytes=...` request header resolved against a resource
/// of known size (RFC 9110 §14). unkernel reads the distro image lazily with
/// range requests, so the asset server must answer them with 206 responses.
enum HTTPRange: Equatable, Sendable {
    /// No Range header (or one this server ignores, e.g. a multi-range or
    /// non-bytes unit): send the whole resource with 200.
    case full
    /// A satisfiable range: send `range` (half-open byte offsets) with 206.
    case partial(Range<Int>)
    /// A syntactically valid but unsatisfiable range: send 416 with
    /// `Content-Range: bytes */size`.
    case unsatisfiable

    /// Resolves `header` (the Range header's value, or nil) for a resource of `size` bytes.
    static func resolve(_ header: String?, size: Int) -> HTTPRange {
        guard let header else { return .full }
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bytes=") else { return .full }
        let spec = trimmed.dropFirst("bytes=".count).trimmingCharacters(in: .whitespaces)
        // Multi-range responses (multipart/byteranges) are optional; a server may
        // answer them with the full resource, which every client accepts.
        guard !spec.contains(","), let dash = spec.firstIndex(of: "-") else { return .full }
        let startText = spec[..<dash].trimmingCharacters(in: .whitespaces)
        let endText = spec[spec.index(after: dash)...].trimmingCharacters(in: .whitespaces)

        if startText.isEmpty {
            // Suffix range: the last N bytes.
            guard let suffix = Int(endText), suffix >= 0 else { return .full }
            guard suffix > 0, size > 0 else { return .unsatisfiable }
            return .partial(max(0, size - suffix)..<size)
        }
        guard let start = Int(startText), start >= 0 else { return .full }
        guard start < size else { return .unsatisfiable }
        if endText.isEmpty { return .partial(start..<size) }
        guard let end = Int(endText), end >= 0 else { return .full }
        guard end >= start else { return .full } // invalid: ignore the header
        return .partial(start..<(min(end, size - 1) + 1))
    }

    /// The `Content-Range` header value for this range, if any.
    func contentRange(size: Int) -> String? {
        switch self {
        case .full: return nil
        case let .partial(r): return "bytes \(r.lowerBound)-\(r.upperBound - 1)/\(size)"
        case .unsatisfiable: return "bytes */\(size)"
        }
    }
}

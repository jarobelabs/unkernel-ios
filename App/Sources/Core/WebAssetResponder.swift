// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// Turns a request for a bundled web asset into a response, independent of the
/// transport (the WKURLSchemeHandler that serves `unkernel://app/`). Pure
/// enough to unit-test: path resolution, MIME type, ranges and headers.
struct WebAssetResponder: Sendable {
    /// The directory holding index.html, app.js, unkernel.wasm, alpine.erofs.
    let root: URL

    struct Response: Sendable {
        var status: Int
        var headers: [String: String]
        /// The file to read the body from (nil: no body).
        var file: URL?
        /// The byte range of `file` to send.
        var bodyRange: Range<Int>
    }

    /// Headers on every response. COOP + COEP make the page cross-origin
    /// isolated where the engine supports it (SharedArrayBuffer, needed only
    /// for SMP / worker transport); CORP lets those assets load under COEP.
    /// The assets are immutable within an app version, but the web view's
    /// HTTP cache is not needed (the bytes are local), so no-store keeps
    /// 13 MB of wasm out of the cache.
    static let commonHeaders: [String: String] = [
        "Cross-Origin-Opener-Policy": "same-origin",
        "Cross-Origin-Embedder-Policy": "require-corp",
        "Cross-Origin-Resource-Policy": "same-origin",
        "X-Content-Type-Options": "nosniff",
        "Cache-Control": "no-store",
        "Accept-Ranges": "bytes",
    ]

    /// Maps a URL path ("/", "/app.js") to a file under `root`, refusing
    /// anything that escapes it. Returns nil for a bad path.
    func fileURL(forPath rawPath: String) -> URL? {
        let path = rawPath.removingPercentEncoding ?? rawPath
        var parts: [String] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." { continue }
            if component == ".." || component.contains("\\") || component.hasPrefix(".") { return nil }
            parts.append(String(component))
        }
        if parts.isEmpty { parts = ["index.html"] }
        var url = root
        for part in parts { url.appendPathComponent(part, isDirectory: false) }
        let standardRoot = root.standardizedFileURL.path
        guard url.standardizedFileURL.path.hasPrefix(standardRoot + "/") else { return nil }
        return url
    }

    func respond(method: String, path: String, rangeHeader: String?) -> Response {
        var headers = Self.commonHeaders
        let upper = method.uppercased()
        guard upper == "GET" || upper == "HEAD" else {
            headers["Allow"] = "GET, HEAD"
            headers["Content-Length"] = "0"
            return Response(status: 405, headers: headers, file: nil, bodyRange: 0..<0)
        }
        guard let file = fileURL(forPath: path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = (attrs[.size] as? NSNumber)?.intValue
        else {
            headers["Content-Type"] = "text/plain; charset=utf-8"
            headers["Content-Length"] = "0"
            return Response(status: 404, headers: headers, file: nil, bodyRange: 0..<0)
        }

        headers["Content-Type"] = MIMEType.forPath(file.path)
        let range = HTTPRange.resolve(rangeHeader, size: size)
        let status: Int
        let body: Range<Int>
        switch range {
        case .full:
            status = 200
            body = 0..<size
        case let .partial(r):
            status = 206
            body = r
        case .unsatisfiable:
            status = 416
            body = 0..<0
        }
        if let contentRange = range.contentRange(size: size) { headers["Content-Range"] = contentRange }
        headers["Content-Length"] = String(body.count)
        let sendBody = upper == "GET" && !body.isEmpty
        return Response(status: status, headers: headers, file: sendBody ? file : nil, bodyRange: sendBody ? body : 0..<0)
    }
}

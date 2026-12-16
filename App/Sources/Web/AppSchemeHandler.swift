// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import WebKit
import os

/// Serves the bundled web build (App/Web/) to the web view at
/// `unkernel://app/...`. WebKit treats a scheme with a WKURLSchemeHandler as a
/// secure context, so WebAssembly, IndexedDB, Web Workers from blob: URLs and
/// fetch() with Range all work, and the origin stays the same across launches
/// (which a loopback server on a random port would not give: the persistent
/// data disk lives in that origin's IndexedDB). See README, "Serving the web
/// build".
final class AppSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "unkernel"
    static let host = "app"
    static var startURL: URL { URL(string: "\(scheme)://\(host)/index.html")! }

    private let responder: WebAssetResponder
    /// Tasks still streaming a body; WebKit raises if a stopped task is used.
    private var active = Set<ObjectIdentifier>()
    private let log = Logger(subsystem: "dev.jarobe.unkernel", category: "assets")
    /// Body chunk size: big enough to keep the 13 MB kernel quick, small enough
    /// that the main thread is never held for long.
    private let chunkSize = 1 << 20

    init(root: URL) {
        responder = WebAssetResponder(root: root)
    }

    static var bundledWebRoot: URL {
        Bundle.main.resourceURL!.appendingPathComponent("Web", isDirectory: true)
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let request = task.request
        guard let url = request.url, url.host == Self.host else {
            task.didFailWithError(URLError(.unsupportedURL))
            return
        }
        let method = request.httpMethod ?? "GET"
        let range = request.value(forHTTPHeaderField: "Range")
        let res = responder.respond(method: method, path: url.path, rangeHeader: range)
        if res.status >= 400 {
            log.error("\(method, privacy: .public) \(url.path, privacy: .public) -> \(res.status)")
        }

        guard let http = HTTPURLResponse(url: url, statusCode: res.status, httpVersion: "HTTP/1.1", headerFields: res.headers) else {
            task.didFailWithError(URLError(.cannotParseResponse))
            return
        }
        task.didReceive(http)

        guard let file = res.file, !res.bodyRange.isEmpty else {
            task.didFinish()
            return
        }
        let data: Data
        do {
            // Mapped: only the pages a range touches are read from flash.
            data = try Data(contentsOf: file, options: .alwaysMapped)
        } catch {
            task.didFailWithError(error)
            return
        }
        let id = ObjectIdentifier(task)
        let body = res.bodyRange
        if body.count <= chunkSize {
            task.didReceive(data.subdata(in: body))
            task.didFinish()
            return
        }
        // Large bodies go out in chunks across run-loop turns, so a stop
        // (navigation, reload) can interrupt them.
        active.insert(id)
        Task { @MainActor [weak self] in
            var offset = body.lowerBound
            while offset < body.upperBound {
                guard let self, self.active.contains(id) else { return }
                let end = min(offset + self.chunkSize, body.upperBound)
                task.didReceive(data.subdata(in: offset..<end))
                offset = end
                await Task.yield()
            }
            guard let self, self.active.remove(id) != nil else { return }
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        active.remove(ObjectIdentifier(task))
    }
}

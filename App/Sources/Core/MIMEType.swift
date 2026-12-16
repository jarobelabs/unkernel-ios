// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// Content types for the bundled web assets. WebAssembly streaming compilation
/// (`WebAssembly.compileStreaming`) insists on `application/wasm`, and module
/// scripts on a JavaScript type, so this cannot be left to a generic default.
enum MIMEType {
    static func forPath(_ path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json", "map": return "application/json; charset=utf-8"
        case "wasm": return "application/wasm"
        case "txt", "md": return "text/plain; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "ico": return "image/x-icon"
        case "woff2": return "font/woff2"
        // Disk images (alpine.erofs) and anything else: opaque bytes.
        default: return "application/octet-stream"
        }
    }
}

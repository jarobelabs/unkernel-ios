// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// Which links tapped in the terminal the app opens. The page already filters
/// to http(s) (web/src/main.ts openLink), but the guest controls what is
/// printed, so native checks again before anything leaves the app.
enum LinkPolicy {
    /// Longer than any real link; an OAuth URL is well under 2 KB.
    static let maxLength = 8 * 1024

    /// The URL to open for `raw`, or nil if it is not a plain http(s) link with a host.
    static func openableURL(_ raw: String) -> URL? {
        guard !raw.isEmpty, raw.utf8.count <= maxLength else { return nil }
        guard !raw.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }
        guard let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              let url = components.url
        else { return nil }
        return url
    }
}

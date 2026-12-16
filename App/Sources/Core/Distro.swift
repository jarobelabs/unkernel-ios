// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// The bundled Linux distributions (App/Web/<name>.erofs). Debian is the
/// default, as on unkernel.dev.
enum Distro: String, CaseIterable, Identifiable, Sendable {
    case debian
    case alpine

    static let `default`: Distro = .debian

    var id: String { rawValue }

    /// The image file next to index.html.
    var fileName: String { "\(rawValue).erofs" }

    var displayName: String {
        switch self {
        case .debian: "Debian 13"
        case .alpine: "Alpine 3.24"
        }
    }

    /// Picks the distro to boot: the preferred one if its image is in the
    /// bundle, else the first one that is (a dev build without
    /// Scripts/fetch-distros.sh has no debian.erofs). `fellBack` says so.
    static func resolve(preferred: Distro, isAvailable: (Distro) -> Bool) -> (distro: Distro, fellBack: Bool)? {
        if isAvailable(preferred) { return (preferred, false) }
        if let other = allCases.first(where: { $0 != preferred && isAvailable($0) }) { return (other, true) }
        return nil
    }
}

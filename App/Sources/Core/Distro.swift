// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// The bundled Linux distributions (App/Web/<name>.erofs). Debian is the
/// default, as on unkernel.dev.
enum Distro: String, CaseIterable, Identifiable, Codable, Sendable {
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

    /// The name without a version, for default machine names.
    var shortName: String {
        switch self {
        case .debian: "Debian"
        case .alpine: "Alpine"
        }
    }
}

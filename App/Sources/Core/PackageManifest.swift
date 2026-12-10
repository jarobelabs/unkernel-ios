// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// The installed packages of a bundled distro image, with each one's license
/// and where its source is: App/Resources/Licenses/<distro>-packages.tsv,
/// written by Scripts/gen-manifests.sh from the image itself.
///
/// Format: "# key: value" metadata lines (image, file, sha256, generated),
/// then a tab-separated header row (`columns`), then one row per package.
struct PackageManifest: Sendable, Equatable {
    struct Package: Sendable, Equatable, Identifiable {
        var name: String
        var version: String
        /// Debian source package, or Alpine aports origin.
        var source: String
        var sourceVersion: String
        var license: String
        /// snapshot.debian.org + sources.debian.org, or the aports commit.
        var sourceURLs: [URL]

        var id: String { "\(name) \(version)" }
    }

    static let columns = ["name", "version", "source", "source_version", "license", "source_url"]

    var metadata: [String: String]
    var packages: [Package]

    /// "debian-13.7-f690ed220a14dcec"
    var image: String? { metadata["image"] }
    /// SHA-256 of the image the manifest was read from; equals build-info.json's.
    var sha256: String? { metadata["sha256"] }

    enum ParseError: Error, Equatable {
        case missingHeader
        case unexpectedHeader([String])
        case badRow(line: Int, fieldCount: Int)
    }

    static func parse(_ text: String) throws -> PackageManifest {
        var metadata: [String: String] = [:]
        var packages: [Package] = []
        var sawHeader = false
        for (index, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : String(raw)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                let body = line.dropFirst().trimmingCharacters(in: .whitespaces)
                if let colon = body.firstIndex(of: ":") {
                    let key = body[..<colon].trimmingCharacters(in: .whitespaces)
                    let value = body[body.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    if !key.isEmpty, metadata[key] == nil { metadata[key] = value }
                }
                continue
            }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if !sawHeader {
                guard fields == columns else { throw ParseError.unexpectedHeader(fields) }
                sawHeader = true
                continue
            }
            guard fields.count == columns.count else {
                throw ParseError.badRow(line: index + 1, fieldCount: fields.count)
            }
            packages.append(Package(
                name: fields[0], version: fields[1], source: fields[2], sourceVersion: fields[3],
                license: fields[4],
                sourceURLs: fields[5].split(separator: " ").compactMap { URL(string: String($0)) }
            ))
        }
        guard sawHeader else { throw ParseError.missingHeader }
        return PackageManifest(metadata: metadata, packages: packages)
    }

    /// Packages whose name, license or source contains `query` (case-insensitive); all when empty.
    func filtered(by query: String) -> [Package] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return packages }
        return packages.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || $0.license.localizedCaseInsensitiveContains(q)
                || $0.source.localizedCaseInsensitiveContains(q)
        }
    }

    /// The bundled file for a distro, under Licenses/.
    static func fileName(for distro: Distro) -> String {
        switch distro {
        case .debian: "debian-13-packages.tsv"
        case .alpine: "alpine-3.24-packages.tsv"
        }
    }

    static func load(_ distro: Distro, bundle: Bundle = .main) throws -> PackageManifest {
        guard let text = BundledLicense.text(fileName(for: distro), bundle: bundle) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try parse(text)
    }
}

/// License texts and notices bundled under Licenses/ (App/Resources/Licenses).
enum BundledLicense {
    static func text(_ file: String, bundle: Bundle = .main) -> String? {
        let name = (file as NSString).deletingPathExtension
        let ext = (file as NSString).pathExtension
        guard let url = bundle.url(forResource: name, withExtension: ext, subdirectory: "Licenses")
            ?? bundle.url(forResource: name, withExtension: ext)
        else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

/// The GPL-2.0 §3(b) written offer. Its text is SOURCE-OFFER.md (bundled as
/// Licenses/SOURCE-OFFER.md); this is the one place in Swift for the contact
/// address, which must match the file (a unit test checks).
enum SourceOffer {
    static let contactEmail = "shuff@jarobe.dev"
    static let file = "SOURCE-OFFER.md"
    static let appRepository = "https://github.com/jarobelabs/unkernel-ios"
    static let appLicenseFile = "unkernel-ios-LICENSE.txt"
}

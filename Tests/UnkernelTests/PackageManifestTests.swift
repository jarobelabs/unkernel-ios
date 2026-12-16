// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

/// The package manifests, license texts and written offer that ship in the
/// app (App/Resources/Licenses, bundled into this test target too).
final class PackageManifestTests: XCTestCase {
    private var bundle: Bundle { Bundle(for: Self.self) }

    /// The repository root, for checking bundled copies against their sources.
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static let fixture = """
    # image: debian-13.7-test
    # file: debian.erofs
    # sha256: abc123
    # generated: 2026-12-10 by Scripts/gen-manifests.sh
    name\tversion\tsource\tsource_version\tlicense\tsource_url
    bash\t5.2.37-2\tbash\t5.2.37-2\tGPL-3+\thttps://snapshot.debian.org/package/bash/5.2.37-2/ https://sources.debian.org/src/bash/5.2.37-2/
    libc6\t2.41-12\tglibc\t2.41-12\tLGPL-2.1+; GPL-2+\thttps://snapshot.debian.org/package/glibc/2.41-12/

    """

    // MARK: Parsing

    func testParsesMetadataAndRows() throws {
        let m = try PackageManifest.parse(Self.fixture)
        XCTAssertEqual(m.image, "debian-13.7-test")
        XCTAssertEqual(m.sha256, "abc123")
        XCTAssertEqual(m.metadata["generated"], "2026-12-10 by Scripts/gen-manifests.sh")
        XCTAssertEqual(m.packages.map(\.name), ["bash", "libc6"])
        let libc = m.packages[1]
        XCTAssertEqual(libc.source, "glibc")
        XCTAssertEqual(libc.sourceVersion, "2.41-12")
        XCTAssertEqual(libc.license, "LGPL-2.1+; GPL-2+")
        XCTAssertEqual(m.packages[0].sourceURLs.map { $0.host() },["snapshot.debian.org", "sources.debian.org"])
    }

    func testFilterMatchesNameLicenseAndSource() throws {
        let m = try PackageManifest.parse(Self.fixture)
        XCTAssertEqual(m.filtered(by: "").count, 2)
        XCTAssertEqual(m.filtered(by: "BASH").map(\.name), ["bash"])
        XCTAssertEqual(m.filtered(by: "lgpl").map(\.name), ["libc6"])
        XCTAssertEqual(m.filtered(by: "glibc").map(\.name), ["libc6"])
        XCTAssertTrue(m.filtered(by: "nothing-like-this").isEmpty)
    }

    func testRejectsMalformedInput() {
        XCTAssertThrowsError(try PackageManifest.parse("# image: x\n")) {
            XCTAssertEqual($0 as? PackageManifest.ParseError, .missingHeader)
        }
        XCTAssertThrowsError(try PackageManifest.parse("name\tversion\n")) {
            XCTAssertEqual($0 as? PackageManifest.ParseError, .unexpectedHeader(["name", "version"]))
        }
        let short = PackageManifest.columns.joined(separator: "\t") + "\nbash\t5.2\n"
        XCTAssertThrowsError(try PackageManifest.parse(short)) {
            XCTAssertEqual($0 as? PackageManifest.ParseError, .badRow(line: 2, fieldCount: 2))
        }
    }

    // MARK: Bundled manifests

    private func bundledManifest(_ distro: Distro, file: StaticString = #filePath, line: UInt = #line) throws -> PackageManifest {
        do {
            return try PackageManifest.load(distro, bundle: bundle)
        } catch {
            XCTFail("\(PackageManifest.fileName(for: distro)) missing or unreadable (\(error)); run Scripts/gen-manifests.sh and commit it", file: file, line: line)
            throw error
        }
    }

    func testBundledManifestsAreCompleteAndMatchTheImages() throws {
        let info = BuildInfo.load(from: try XCTUnwrap(bundle.resourceURL))
        let entries = try XCTUnwrap(info.distros, "build-info.json has no distros")
        for distro in Distro.allCases {
            let m = try bundledManifest(distro)
            let entry = try XCTUnwrap(entries.first { $0.name == distro.rawValue })
            // A manifest can't go stale relative to the image it describes.
            XCTAssertEqual(m.sha256, entry.sha256, "\(distro): manifest is for another image; rerun Scripts/gen-manifests.sh")
            XCTAssertEqual(m.image, entry.image, "\(distro)")
            XCTAssertGreaterThan(m.packages.count, 0, "\(distro)")
            for p in m.packages {
                XCTAssertFalse(p.name.isEmpty, "\(distro)")
                XCTAssertFalse(p.version.isEmpty, "\(distro) \(p.name)")
                XCTAssertFalse(p.source.isEmpty, "\(distro) \(p.name)")
                XCTAssertFalse(p.sourceVersion.isEmpty, "\(distro) \(p.name)")
                XCTAssertFalse(p.license.isEmpty, "\(distro) \(p.name)")
                XCTAssertFalse(p.license.hasPrefix("MISSING"), "\(distro) \(p.name): no copyright file in the image")
                XCTAssertFalse(p.sourceURLs.isEmpty, "\(distro) \(p.name)")
            }
            XCTAssertEqual(m.packages.map(\.name), m.packages.map(\.name).sorted(), "\(distro): rows sorted by name")
        }
    }

    func testBundledManifestsContainBasePackages() throws {
        let debian = Set(try bundledManifest(.debian).packages.map(\.name))
        for name in ["bash", "coreutils", "apt"] {
            XCTAssertTrue(debian.contains(name), "Debian manifest lacks \(name)")
        }
        XCTAssertTrue(try bundledManifest(.alpine).packages.contains { $0.name == "busybox" })
    }

    // MARK: License texts and the written offer

    func testAppLicenseIsBundledAndMatchesTheRootLicense() throws {
        let text = try XCTUnwrap(BundledLicense.text(SourceOffer.appLicenseFile, bundle: bundle))
        XCTAssertTrue(text.contains("either version 2 of the License, or\n(at your option) any later version."))
        XCTAssertTrue(text.contains("GNU GENERAL PUBLIC LICENSE"))
        XCTAssertTrue(text.contains("END OF TERMS AND CONDITIONS"))
        let root = try String(contentsOf: Self.repoRoot.appendingPathComponent("LICENSE"), encoding: .utf8)
        XCTAssertEqual(text, root, "Licenses/\(SourceOffer.appLicenseFile) differs from LICENSE (Scripts/build-web.sh copies it)")
        // The license body itself is the unmodified GPL-2.0 the kernel ships with.
        let gpl = try XCTUnwrap(BundledLicense.text("unkernel-LICENSE.txt", bundle: bundle))
        XCTAssertTrue(root.hasSuffix(gpl), "LICENSE must end with the verbatim GPL-2.0 text")
    }

    func testSourceOfferIsBundledAndComplete() throws {
        let text = try XCTUnwrap(BundledLicense.text(SourceOffer.file, bundle: bundle))
        let root = try String(contentsOf: Self.repoRoot.appendingPathComponent(SourceOffer.file), encoding: .utf8)
        XCTAssertEqual(text, root, "Licenses/\(SourceOffer.file) differs from \(SourceOffer.file) (Scripts/build-web.sh copies it)")
        let info = BuildInfo.load(from: try XCTUnwrap(bundle.resourceURL))
        for needle in [
            "three years",
            "cost of physically performing the distribution",
            SourceOffer.contactEmail,
            info.unkernelCommit,
            info.unkernelTag,
            "snapshot.debian.org",
            "sources.debian.org",
            "aports/-/tree/v3.24.4",
            SourceOffer.appRepository,
        ] {
            XCTAssertTrue(text.contains(needle), "SOURCE-OFFER.md lacks \(needle)")
        }
        for distro in Distro.allCases {
            XCTAssertTrue(text.contains(PackageManifest.fileName(for: distro)), "SOURCE-OFFER.md doesn't point to the \(distro) manifest")
            if let image = info.image(of: distro) {
                XCTAssertTrue(text.contains(image), "SOURCE-OFFER.md doesn't name \(image)")
            }
        }
    }
}

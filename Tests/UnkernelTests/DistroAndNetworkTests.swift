// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

final class DistroAndNetworkTests: XCTestCase {
    func testDebianIsTheDefault() {
        XCTAssertEqual(Distro.default, .debian)
        XCTAssertEqual(Distro.debian.fileName, "debian.erofs")
        XCTAssertEqual(Distro.alpine.fileName, "alpine.erofs")
    }

    func testResolveFallsBackWhenImageMissing() {
        let both = Distro.resolve(preferred: .debian) { _ in true }
        XCTAssertEqual(both?.distro, .debian)
        XCTAssertEqual(both?.fellBack, false)

        let alpineOnly = Distro.resolve(preferred: .debian) { $0 == .alpine }
        XCTAssertEqual(alpineOnly?.distro, .alpine)
        XCTAssertEqual(alpineOnly?.fellBack, true)

        XCTAssertNil(Distro.resolve(preferred: .debian) { _ in false })
    }

    func testSettingsDefaultsAndPersistence() {
        let name = "uk-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertTrue(settings.networkEnabled)
        XCTAssertEqual(settings.distro, .debian)
        settings.networkEnabled = false
        settings.distro = .alpine
        let reloaded = AppSettings(defaults: defaults)
        XCTAssertFalse(reloaded.networkEnabled)
        XCTAssertEqual(reloaded.distro, .alpine)
        defaults.set("gentoo", forKey: "machine.distro")
        XCTAssertEqual(AppSettings(defaults: defaults).distro, .debian)
    }

    func testResolverLiteralsAndBadNames() {
        XCTAssertEqual(DNSResolver.resolveIPv4("192.0.2.7").addresses, ["192.0.2.7"])
        XCTAssertEqual(DNSResolver.resolveIPv4("localhost").addresses?.contains("127.0.0.1"), true)
        XCTAssertEqual(DNSResolver.resolveIPv4("").code, "ENOTFOUND")
        XCTAssertEqual(DNSResolver.resolveIPv4(String(repeating: "a", count: 300)).code, "ENOTFOUND")
    }

    func testCommittedBuildInfoListsBothDistros() throws {
        let web = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/Web")
        guard FileManager.default.fileExists(atPath: web.path) else { throw XCTSkip("source tree not reachable") }
        let info = BuildInfo.load(from: web)
        XCTAssertEqual(info.image(of: .debian), "debian-13.7-f690ed220a14dcec")
        XCTAssertEqual(info.image(of: .alpine), "alpine-3.24.4-aec4c39d8fbadfdc")
    }
}

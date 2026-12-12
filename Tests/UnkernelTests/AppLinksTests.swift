// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

final class AppLinksTests: XCTestCase {
    func testAllLinksAreHTTPSWithHost() {
        for url in AppLinks.all {
            XCTAssertEqual(url.scheme, "https", url.absoluteString)
            XCTAssertNotNil(url.host, url.absoluteString)
        }
    }

    func testPrivacyPolicy() {
        XCTAssertEqual(AppLinks.privacyPolicy.host, "unkernel.jarobe.dev")
        XCTAssertEqual(AppLinks.privacyPolicy.path, "/privacy")
    }

    func testSupport() {
        XCTAssertEqual(AppLinks.support.host, "unkernel.jarobe.dev")
        XCTAssertEqual(AppLinks.support.path, "/support")
    }

    func testAppSource() {
        XCTAssertEqual(AppLinks.appSource.host, "github.com")
        XCTAssertEqual(AppLinks.appSource.path, "/jarobelabs/unkernel-ios")
    }

    func testUnkernelProject() {
        XCTAssertEqual(AppLinks.unkernelProject.absoluteString, "https://unkernel.dev")
    }

    func testNoLegacyPathStyleURLs() {
        for url in AppLinks.all {
            XCTAssertFalse(url.absoluteString.contains("jarobe.dev/unkernel"), url.absoluteString)
        }
    }
}

// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

final class LinkPolicyTests: XCTestCase {
    func testLongOAuthURLPassesUnchanged() {
        let raw = "https://claude.ai/oauth/authorize?code=true&client_id=9d1c250a-e61b-44d9-88ed-5944d1962f5e"
            + "&response_type=code&redirect_uri=https%3A%2F%2Fconsole.anthropic.com%2Foauth%2Fcode%2Fcallback"
            + "&scope=org%3Acreate_api_key+user%3Aprofile+user%3Ainference"
            + "&code_challenge=" + String(repeating: "a", count: 43)
            + "&code_challenge_method=S256&state=" + String(repeating: "b", count: 43)
        XCTAssertEqual(LinkPolicy.openableURL(raw)?.absoluteString, raw)
    }

    func testPlainHTTPAllowed() {
        XCTAssertEqual(LinkPolicy.openableURL("http://x")?.absoluteString, "http://x")
        XCTAssertNotNil(LinkPolicy.openableURL("HTTPS://example.com/path"))
    }

    func testOtherSchemesRejected() {
        XCTAssertNil(LinkPolicy.openableURL("javascript:alert(1)"))
        XCTAssertNil(LinkPolicy.openableURL("file:///etc/passwd"))
        XCTAssertNil(LinkPolicy.openableURL("unkernel://app/"))
        XCTAssertNil(LinkPolicy.openableURL("data:text/html,hi"))
        XCTAssertNil(LinkPolicy.openableURL("ftp://example.com/"))
        XCTAssertNil(LinkPolicy.openableURL("tel:+15555550100"))
    }

    func testMalformedRejected() {
        XCTAssertNil(LinkPolicy.openableURL(""))
        XCTAssertNil(LinkPolicy.openableURL("https://"))
        XCTAssertNil(LinkPolicy.openableURL("https:///path"))
        XCTAssertNil(LinkPolicy.openableURL("example.com"))
        XCTAssertNil(LinkPolicy.openableURL("https://example.com/a b"))
        XCTAssertNil(LinkPolicy.openableURL("https://example.com/\n"))
    }

    func testLengthLimit() {
        let base = "https://example.com/?q="
        let fits = base + String(repeating: "a", count: LinkPolicy.maxLength - base.count)
        XCTAssertNotNil(LinkPolicy.openableURL(fits))
        XCTAssertNil(LinkPolicy.openableURL(fits + "a"))
    }
}

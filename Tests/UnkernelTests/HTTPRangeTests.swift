// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

final class HTTPRangeTests: XCTestCase {
    func testNoHeaderIsFull() {
        XCTAssertEqual(HTTPRange.resolve(nil, size: 100), .full)
    }

    func testClosedRange() {
        XCTAssertEqual(HTTPRange.resolve("bytes=0-9", size: 100), .partial(0..<10))
        XCTAssertEqual(HTTPRange.resolve("bytes=1024-1031", size: 4_046_848), .partial(1024..<1032))
    }

    func testOpenEndedRange() {
        XCTAssertEqual(HTTPRange.resolve("bytes=90-", size: 100), .partial(90..<100))
    }

    func testEndClampedToSize() {
        XCTAssertEqual(HTTPRange.resolve("bytes=50-1000", size: 100), .partial(50..<100))
    }

    func testSuffixRange() {
        XCTAssertEqual(HTTPRange.resolve("bytes=-10", size: 100), .partial(90..<100))
        XCTAssertEqual(HTTPRange.resolve("bytes=-500", size: 100), .partial(0..<100))
        XCTAssertEqual(HTTPRange.resolve("bytes=-0", size: 100), .unsatisfiable)
    }

    func testStartPastEndIsUnsatisfiable() {
        XCTAssertEqual(HTTPRange.resolve("bytes=100-", size: 100), .unsatisfiable)
        XCTAssertEqual(HTTPRange.resolve("bytes=200-300", size: 100), .unsatisfiable)
        XCTAssertEqual(HTTPRange.resolve("bytes=0-0", size: 0), .unsatisfiable)
    }

    func testIgnoredForms() {
        // Multi-range, other units, garbage and inverted ranges fall back to the whole resource.
        XCTAssertEqual(HTTPRange.resolve("bytes=0-1,5-6", size: 100), .full)
        XCTAssertEqual(HTTPRange.resolve("items=0-1", size: 100), .full)
        XCTAssertEqual(HTTPRange.resolve("bytes=abc", size: 100), .full)
        XCTAssertEqual(HTTPRange.resolve("bytes=9-3", size: 100), .full)
    }

    func testWhitespaceAndCase() {
        XCTAssertEqual(HTTPRange.resolve("  Bytes= 5 - 6 ", size: 100), .partial(5..<7))
    }

    func testContentRange() {
        XCTAssertEqual(HTTPRange.partial(0..<10).contentRange(size: 100), "bytes 0-9/100")
        XCTAssertEqual(HTTPRange.unsatisfiable.contentRange(size: 100), "bytes */100")
        XCTAssertNil(HTTPRange.full.contentRange(size: 100))
    }
}

// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

final class USBCompletionRegistryTests: XCTestCase {
    private final class Results: @unchecked Sendable {
        // @unchecked: the registry runs completions on the calling thread.
        var values: [USBSerialError?] = []
    }

    func testEachCompletionRunsOnce() {
        let registry = USBCompletionRegistry()
        let results = Results()
        let token = registry.add(owner: 1) { results.values.append($0) }
        XCTAssertNotEqual(token, 0)
        registry.complete(token, error: nil)
        registry.complete(token, error: .detached)
        registry.failAll(owner: 1, error: .closed)
        XCTAssertEqual(results.values, [nil])
        XCTAssertEqual(registry.count, 0)
    }

    func testFailAllOnlyTouchesItsOwner() {
        let registry = USBCompletionRegistry()
        let results = Results()
        let first = registry.add(owner: 1) { results.values.append($0) }
        let second = registry.add(owner: 2) { results.values.append($0) }
        registry.failAll(owner: 1, error: .closed)
        XCTAssertEqual(results.values, [.closed])
        registry.complete(first, error: nil) // a late driver reply
        XCTAssertEqual(results.values.count, 1)
        registry.complete(second, error: .busy)
        XCTAssertEqual(results.values, [.closed, .busy])
    }

    func testRemoveForgetsAnUnsentCall() {
        let registry = USBCompletionRegistry()
        let results = Results()
        let token = registry.add(owner: 1) { results.values.append($0) }
        registry.remove(token)
        registry.complete(token, error: nil)
        XCTAssertTrue(results.values.isEmpty)
    }
}

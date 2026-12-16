// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

final class WebAssetResponderTests: XCTestCase {
    private var root: URL!
    private var responder: WebAssetResponder!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("uk-web-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("<!doctype html>".utf8).write(to: root.appendingPathComponent("index.html"))
        try Data("export {}".utf8).write(to: root.appendingPathComponent("app.js"))
        try Data([0x00, 0x61, 0x73, 0x6D, 0x01, 0, 0, 0]).write(to: root.appendingPathComponent("unkernel.wasm"))
        try Data((0..<256).map { UInt8($0) }).write(to: root.appendingPathComponent("alpine.erofs"))
        responder = WebAssetResponder(root: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testRootServesIndex() {
        let r = responder.respond(method: "GET", path: "/", rangeHeader: nil)
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(r.headers["Content-Type"], "text/html; charset=utf-8")
        XCTAssertEqual(r.file?.lastPathComponent, "index.html")
        XCTAssertEqual(r.bodyRange, 0..<15)
        XCTAssertEqual(r.headers["Content-Length"], "15")
    }

    func testIsolationHeadersOnEveryResponse() {
        for path in ["/", "/app.js", "/missing"] {
            let r = responder.respond(method: "GET", path: path, rangeHeader: nil)
            XCTAssertEqual(r.headers["Cross-Origin-Opener-Policy"], "same-origin", path)
            XCTAssertEqual(r.headers["Cross-Origin-Embedder-Policy"], "require-corp", path)
            XCTAssertEqual(r.headers["Cross-Origin-Resource-Policy"], "same-origin", path)
        }
    }

    func testMimeTypes() {
        XCTAssertEqual(responder.respond(method: "GET", path: "/unkernel.wasm", rangeHeader: nil).headers["Content-Type"], "application/wasm")
        XCTAssertEqual(responder.respond(method: "GET", path: "/app.js", rangeHeader: nil).headers["Content-Type"], "text/javascript; charset=utf-8")
        XCTAssertEqual(responder.respond(method: "GET", path: "/alpine.erofs", rangeHeader: nil).headers["Content-Type"], "application/octet-stream")
        XCTAssertEqual(MIMEType.forPath("app.css"), "text/css; charset=utf-8")
        XCTAssertEqual(MIMEType.forPath("BUILD-INFO.JSON"), "application/json; charset=utf-8")
    }

    func testRangeRequest() {
        let r = responder.respond(method: "GET", path: "/alpine.erofs", rangeHeader: "bytes=16-31")
        XCTAssertEqual(r.status, 206)
        XCTAssertEqual(r.bodyRange, 16..<32)
        XCTAssertEqual(r.headers["Content-Range"], "bytes 16-31/256")
        XCTAssertEqual(r.headers["Content-Length"], "16")
        XCTAssertEqual(r.headers["Accept-Ranges"], "bytes")
    }

    func testUnsatisfiableRange() {
        let r = responder.respond(method: "GET", path: "/alpine.erofs", rangeHeader: "bytes=300-")
        XCTAssertEqual(r.status, 416)
        XCTAssertEqual(r.headers["Content-Range"], "bytes */256")
        XCTAssertNil(r.file)
    }

    func testHeadHasNoBody() {
        let r = responder.respond(method: "HEAD", path: "/alpine.erofs", rangeHeader: nil)
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(r.headers["Content-Length"], "256")
        XCTAssertNil(r.file)
    }

    func testMissingFileIs404() {
        XCTAssertEqual(responder.respond(method: "GET", path: "/nope.js", rangeHeader: nil).status, 404)
    }

    func testDirectoryIs404() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        XCTAssertEqual(responder.respond(method: "GET", path: "/sub", rangeHeader: nil).status, 404)
    }

    func testTraversalIsRefused() {
        XCTAssertNil(responder.fileURL(forPath: "/../etc/passwd"))
        XCTAssertNil(responder.fileURL(forPath: "/%2E%2E/secret"))
        XCTAssertNil(responder.fileURL(forPath: "/.hidden"))
        XCTAssertEqual(responder.respond(method: "GET", path: "/../index.html", rangeHeader: nil).status, 404)
    }

    func testPercentEncodedPath() throws {
        try Data("x".utf8).write(to: root.appendingPathComponent("a b.txt"))
        XCTAssertEqual(responder.respond(method: "GET", path: "/a%20b.txt", rangeHeader: nil).status, 200)
    }

    func testOtherMethodsRefused() {
        let r = responder.respond(method: "POST", path: "/", rangeHeader: nil)
        XCTAssertEqual(r.status, 405)
        XCTAssertEqual(r.headers["Allow"], "GET, HEAD")
    }

    /// The committed web build is present and complete (catches a forgotten Scripts/build-web.sh).
    func testCommittedWebBuildIsComplete() throws {
        let web = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/Web")
        guard FileManager.default.fileExists(atPath: web.path) else {
            throw XCTSkip("source tree not reachable from the test bundle")
        }
        for file in ["index.html", "app.js", "app.css", "unkernel.wasm", "alpine.erofs", "build-info.json", "SHA256SUMS"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: web.appendingPathComponent(file).path), file)
        }
        let info = BuildInfo.load(from: web)
        XCTAssertNotEqual(info.unkernel, "unknown")
        XCTAssertEqual(info.distroDisplayName.hasPrefix("Debian"), true)
    }
}

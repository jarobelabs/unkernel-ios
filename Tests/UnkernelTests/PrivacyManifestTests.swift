import XCTest

final class PrivacyManifestTests: XCTestCase {
    func testRequiredReasonAPIs() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
        )
        let entries = try XCTUnwrap(plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 2)
        for (category, reason) in [
            ("NSPrivacyAccessedAPICategoryUserDefaults", "CA92.1"),
            ("NSPrivacyAccessedAPICategoryFileTimestamp", "C617.1"),
        ] {
            let entry = try XCTUnwrap(entries.first { $0["NSPrivacyAccessedAPIType"] as? String == category })
            XCTAssertEqual(entry["NSPrivacyAccessedAPITypeReasons"] as? [String], [reason])
        }
    }
}

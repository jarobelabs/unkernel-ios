// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

final class TelemetryPolicyTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let name = "uk-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testShouldSendMatrix() {
        for enabled in [true, false] {
            XCTAssertTrue(TelemetryPolicy.shouldSend(kind: .feedback, crashReportsEnabled: enabled))
            XCTAssertEqual(TelemetryPolicy.shouldSend(kind: .crash, crashReportsEnabled: enabled), enabled)
            XCTAssertEqual(TelemetryPolicy.shouldSend(kind: .error, crashReportsEnabled: enabled), enabled)
            for kind in [TelemetryPolicy.Kind.transaction, .session, .replay, .profile, .log] {
                XCTAssertFalse(TelemetryPolicy.shouldSend(kind: kind, crashReportsEnabled: enabled), "\(kind)")
            }
        }
    }

    func testKindFromEventType() {
        XCTAssertEqual(TelemetryPolicy.kind(eventType: "feedback", isCrash: false), .feedback)
        XCTAssertEqual(TelemetryPolicy.kind(eventType: "transaction", isCrash: false), .transaction)
        XCTAssertEqual(TelemetryPolicy.kind(eventType: nil, isCrash: true), .crash)
        XCTAssertEqual(TelemetryPolicy.kind(eventType: nil, isCrash: false), .error)
        XCTAssertEqual(TelemetryPolicy.kind(eventType: "replay_video", isCrash: false), .replay)
    }

    func testBreadcrumbAllowlist() {
        for crumb in [TelemetryPolicy.Breadcrumb.appLifecycle("background"), .memoryWarning, .vmState("running"), .webContentTerminated("unexpected")] {
            XCTAssertTrue(TelemetryPolicy.allowsBreadcrumb(category: crumb.category, message: crumb.message))
        }
        // SDK automatic categories and anything that could carry terminal or log text are dropped.
        for category in ["ui.lifecycle", "touch", "http", "navigation", "console", "terminal", "log", "keyboard", "data"] {
            XCTAssertFalse(TelemetryPolicy.allowsBreadcrumb(category: category, message: nil), category)
        }
        // An allowlisted category with free text is dropped too.
        XCTAssertFalse(TelemetryPolicy.allowsBreadcrumb(category: "vm.state", message: "root@unkernel:~# cat /data/secret"))
        // Unknown states collapse to a fixed word instead of passing text through.
        XCTAssertEqual(TelemetryPolicy.Breadcrumb.vmState("ls -la /data").message, "other")
    }

    func testSanitizeUserIsAlwaysNil() {
        XCTAssertNil(TelemetryPolicy.sanitize(user: ["id": "installation-id"]))
    }

    func testShareCrashReportsDefaultsOnAndPersists() {
        let defaults = freshDefaults()
        XCTAssertTrue(AppSettings(defaults: defaults).shareCrashReports)
        AppSettings(defaults: defaults).shareCrashReports = false
        XCTAssertFalse(AppSettings(defaults: defaults).shareCrashReports)
        XCTAssertEqual(defaults.object(forKey: "privacy.shareCrashReports") as? Bool, false)
    }

    func testLegacyDiagnosticsOptOutCarriesForward() {
        let defaults = freshDefaults()
        defaults.set(false, forKey: "telemetry.sendDiagnostics")
        XCTAssertFalse(AppSettings(defaults: defaults).shareCrashReports)
        AppSettings(defaults: defaults).shareCrashReports = true
        XCTAssertTrue(AppSettings(defaults: defaults).shareCrashReports)
    }

    func testShareUsageEventsDefaultsOnAndPersists() {
        let defaults = freshDefaults()
        XCTAssertTrue(AppSettings(defaults: defaults).shareUsageEvents)
        AppSettings(defaults: defaults).shareUsageEvents = false
        XCTAssertFalse(AppSettings(defaults: defaults).shareUsageEvents)
        XCTAssertEqual(defaults.object(forKey: "privacy.shareUsageEvents") as? Bool, false)
    }

    /// The privacy manifest must match the App Store Connect App Privacy answers.
    func testPrivacyManifestMatchesLabel() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
        )
        XCTAssertEqual(plist["NSPrivacyTracking"] as? Bool, false)
        XCTAssertEqual((plist["NSPrivacyTrackingDomains"] as? [String])?.count ?? 0, 0)

        let types = try XCTUnwrap(plist["NSPrivacyCollectedDataTypes"] as? [[String: Any]])
        let functionality = "NSPrivacyCollectedDataTypePurposeAppFunctionality"
        let analytics = "NSPrivacyCollectedDataTypePurposeAnalytics"
        let expectedPurposes = [
            "NSPrivacyCollectedDataTypeCrashData": [functionality],
            "NSPrivacyCollectedDataTypeOtherDiagnosticData": [functionality, analytics],
            "NSPrivacyCollectedDataTypeOtherUserContent": [functionality],
            "NSPrivacyCollectedDataTypeProductInteraction": [analytics],
        ]
        XCTAssertEqual(Set(types.compactMap { $0["NSPrivacyCollectedDataType"] as? String }),
                       Set(expectedPurposes.keys))
        XCTAssertEqual(types.count, expectedPurposes.count)
        for type in types {
            let name = try XCTUnwrap(type["NSPrivacyCollectedDataType"] as? String)
            let expected = try XCTUnwrap(expectedPurposes[name])
            let purposes = try XCTUnwrap(type["NSPrivacyCollectedDataTypePurposes"] as? [String])
            XCTAssertEqual(type["NSPrivacyCollectedDataTypeLinked"] as? Bool, false, name)
            XCTAssertEqual(type["NSPrivacyCollectedDataTypeTracking"] as? Bool, false, name)
            XCTAssertEqual(purposes.sorted(), expected.sorted(), name)
        }
    }
}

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

    func testBootPhaseBreadcrumbs() {
        for phase in GuestBootPhase.allCases {
            let crumb = TelemetryPolicy.Breadcrumb.bootPhase(phase.rawValue)
            XCTAssertEqual(crumb.category, "vm.phase")
            XCTAssertEqual(crumb.message, phase.rawValue)
            XCTAssertTrue(TelemetryPolicy.allowsBreadcrumb(category: crumb.category, message: crumb.message))
        }
        XCTAssertEqual(TelemetryPolicy.Breadcrumb.bootPhase("root@unkernel").message, "other")
        XCTAssertFalse(TelemetryPolicy.allowsBreadcrumb(category: "vm.phase", message: "running cat /data"))
        // The policy's fixed words must track the app's enums.
        XCTAssertEqual(TelemetryPolicy.bootPhases, Set(GuestBootPhase.allCases.map(\.rawValue)))
        XCTAssertEqual(TelemetryPolicy.distros, Set(Distro.allCases.map(\.rawValue)))
    }

    func testMemoryContextValues() {
        let context = TelemetryPolicy.MemoryContext(
            host: HostMemorySnapshot(physFootprintBytes: 312_400_000, availableBytes: 2_500_000_000),
            guestMiB: 1024, distro: "debian", jitEnabled: true, bootPhase: "kernel",
            guestTouchedBytes: 64_000_000, estimatedWebContentBytes: -5
        )
        let values = context.values
        XCTAssertEqual(values["host_footprint_mb"] as? Int, 312)
        XCTAssertEqual(values["host_available_mb"] as? Int, 2500)
        XCTAssertEqual(values["guest_mib"] as? Int, 1024)
        XCTAssertEqual(values["distro"] as? String, "debian")
        XCTAssertEqual(values["jit_enabled"] as? Bool, true)
        XCTAssertEqual(values["boot_phase"] as? String, "kernel")
        XCTAssertEqual(values["guest_touched_mb"] as? Int, 64)
        XCTAssertEqual(values["webcontent_estimate_mb"] as? Int, -1)

        let odd = TelemetryPolicy.MemoryContext(
            host: HostMemorySnapshot(physFootprintBytes: -1, availableBytes: 0),
            distro: "ls /data", bootPhase: "secret"
        )
        XCTAssertEqual(odd.values["distro"] as? String, "other")
        XCTAssertEqual(odd.values["boot_phase"] as? String, "other")
        XCTAssertEqual(odd.values["host_footprint_mb"] as? Int, -1)
        XCTAssertNil(odd.values["guest_mib"])

        // Everything MemoryContext produces survives the breadcrumb sanitizer unchanged.
        let sanitized = TelemetryPolicy.sanitizeBreadcrumbData(values)
        XCTAssertEqual(Set((sanitized ?? [:]).keys), Set(values.keys))
    }

    func testSanitizeBreadcrumbDataDropsText() {
        let data: [String: Any] = [
            "host_footprint_mb": 300,
            "guest_mib": "root@unkernel:~# cat /data/secret",
            "distro": "cat /data/secret",
            "boot_phase": "ready",
            "terminal": "hello",
            "url": "https://example.com",
        ]
        let kept = TelemetryPolicy.sanitizeBreadcrumbData(data)
        XCTAssertEqual(Set((kept ?? [:]).keys), ["host_footprint_mb", "boot_phase"])
        XCTAssertNil(TelemetryPolicy.sanitizeBreadcrumbData(["terminal": "hello"]))
        XCTAssertNil(TelemetryPolicy.sanitizeBreadcrumbData(nil))
    }

    func testHostMemorySnapshotReadsThisProcess() {
        let snapshot = HostMemorySnapshot.current()
        XCTAssertGreaterThan(snapshot.physFootprintBytes, 0)
        XCTAssertGreaterThanOrEqual(snapshot.availableBytes, 0)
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

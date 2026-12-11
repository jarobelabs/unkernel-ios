// SPDX-License-Identifier: GPL-2.0-or-later

import XCTest

final class AnalyticsPolicyTests: XCTestCase {
    private let context = AnalyticsPolicy.Context(
        appVersion: "1.0", appBuild: "42", osMajor: "27", deviceModelFamily: "iPad", deviceRAMGB: 8
    )

    func testConfigNoOpForEmptyOrInvalidValues() {
        XCTAssertNil(AnalyticsPolicy.Config.parse(apiKey: "", host: "https://example.com"))
        XCTAssertNil(AnalyticsPolicy.Config.parse(apiKey: "key", host: "http://example.com"))
        XCTAssertNil(AnalyticsPolicy.Config.parse(apiKey: "key", host: "not a url"))
        XCTAssertEqual(AnalyticsPolicy.Config.parse(apiKey: "key", host: "https://eu.posthog.com")?.captureURL.absoluteString,
                       "https://eu.posthog.com/capture/")
    }

    func testOptOut() {
        let config = AnalyticsPolicy.Config.parse(apiKey: "key", host: "https://example.com")
        XCTAssertTrue(AnalyticsPolicy.shouldSend(config: config, shareUsageEvents: true))
        XCTAssertFalse(AnalyticsPolicy.shouldSend(config: config, shareUsageEvents: false))
        XCTAssertFalse(AnalyticsPolicy.shouldSend(config: nil, shareUsageEvents: true))
    }

    func testAllowlistDropsUnknownAndRequiredPropertiesArePresent() throws {
        let config = try XCTUnwrap(AnalyticsPolicy.Config.parse(apiKey: "key", host: "https://example.com"))
        let capture = AnalyticsPolicy.makeCapture(
            config: config, event: .vmBootStarted, distinctID: UUID(), context: context,
            properties: ["memory_mib": 1024, "jit_enabled": true, "distro": "debian", "terminal": "secret", "url": "https://private"]
        )
        XCTAssertNil(capture.properties["terminal"])
        XCTAssertNil(capture.properties["url"])
        XCTAssertEqual(capture.properties["$process_person_profile"], .bool(false))
        XCTAssertEqual(capture.properties["$ip"], .null)
        XCTAssertEqual(capture.properties["$geoip_disable"], .bool(true))
        XCTAssertEqual(capture.properties["app"], .string("unkernel-ios"))
    }

    func testEnumeratedStringValuesRejectUnknownOrFreeFormData() throws {
        let config = try XCTUnwrap(AnalyticsPolicy.Config.parse(apiKey: "key", host: "https://example.com"))
        let stopped = AnalyticsPolicy.makeCapture(
            config: config, event: .vmStopped, distinctID: UUID(), context: context,
            properties: ["reason": "boot_failure", "classification": "probably-memory", "phase": "secret"]
        )
        XCTAssertNil(stopped.properties["reason"])
        XCTAssertNil(stopped.properties["classification"])
        XCTAssertNil(stopped.properties["phase"])
        let boot = AnalyticsPolicy.makeCapture(
            config: config, event: .vmBootStarted, distinctID: UUID(), context: context,
            properties: ["distro": "ubuntu"]
        )
        XCTAssertNil(boot.properties["distro"])

        let valid = AnalyticsPolicy.makeCapture(
            config: config, event: .vmStopped, distinctID: UUID(), context: context,
            properties: ["reason": "user_stop", "classification": "user", "phase": "ready"]
        )
        XCTAssertEqual(valid.properties["reason"], .string("user_stop"))
        XCTAssertEqual(valid.properties["classification"], .string("user"))
        XCTAssertEqual(valid.properties["phase"], .string("ready"))
    }

    func testFixedRequestMetadataDoesNotExposeOSOrLocale() {
        XCTAssertEqual(AnalyticsPolicy.fixedUserAgent, "unkernel-ios-analytics/1")
        XCTAssertEqual(AnalyticsPolicy.fixedAcceptLanguage, "en")
    }

    func testStoppedEventOmitsSecondsWhenGuestWasNeverReady() {
        let beforeReady = AnalyticsPolicy.vmStoppedProperties(
            reason: "error", classification: "unexpected", phase: "compile",
            memoryMiB: 1024, jitEnabled: true, secondsSinceReady: nil
        )
        XCTAssertNil(beforeReady["seconds_since_ready"])
        let afterReady = AnalyticsPolicy.vmStoppedProperties(
            reason: "guest_exit", classification: "user", phase: "ready",
            memoryMiB: 1024, jitEnabled: true, secondsSinceReady: 12
        )
        XCTAssertEqual(afterReady["seconds_since_ready"] as? Int, 12)
    }

    func testQueueDropsOldestAtFifty() {
        var queue = AnalyticsEventQueue()
        for value in 0..<55 { queue.append(Data([UInt8(value)])) }
        XCTAssertEqual(queue.items.count, 50)
        XCTAssertEqual(queue.popFirst(), Data([5]))
    }

    func testJSONBodyShape() throws {
        let config = try XCTUnwrap(AnalyticsPolicy.Config.parse(apiKey: "key", host: "https://example.com"))
        let id = UUID()
        let capture = AnalyticsPolicy.makeCapture(config: config, event: .appLaunched, distinctID: id, context: context,
                                                   timestamp: Date(timeIntervalSince1970: 0))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: AnalyticsPolicy.body(for: capture)) as? [String: Any])
        XCTAssertEqual(json["api_key"] as? String, "key")
        XCTAssertEqual(json["event"] as? String, "app_launched")
        XCTAssertEqual(json["distinct_id"] as? String, id.uuidString)
        XCTAssertNotNil(json["timestamp"] as? String)
        XCTAssertNotNil(json["properties"] as? [String: Any])
    }

    func testExactEventNamesAndPropertySets() {
        XCTAssertEqual(Set(AnalyticsPolicy.Event.allCases.map(\.rawValue)), [
            "app_launched", "vm_boot_started", "vm_boot_completed", "vm_stopped",
            "vm_memory_stepped_down", "memory_probe_finished",
        ])
        XCTAssertEqual(AnalyticsPolicy.eventPropertyNames(.vmBootStarted), ["memory_mib", "jit_enabled", "distro", "device_ram_gb"])
        XCTAssertEqual(AnalyticsPolicy.eventPropertyNames(.vmBootCompleted), ["memory_mib", "jit_enabled", "distro", "device_ram_gb", "boot_ms"])
        XCTAssertEqual(AnalyticsPolicy.eventPropertyNames(.vmStopped), ["reason", "classification", "phase", "memory_mib", "jit_enabled", "seconds_since_ready"])
        XCTAssertEqual(AnalyticsPolicy.eventPropertyNames(.vmMemorySteppedDown), ["from_mib", "to_mib", "reason"])
        XCTAssertEqual(AnalyticsPolicy.eventPropertyNames(.memoryProbeFinished), ["reached_mib", "survived"])
    }

    func testVMStoppedClassificationMapping() {
        XCTAssertEqual(StopClassification.memory.rawValue, "memory")
        XCTAssertEqual(StopClassification.unexpected.rawValue, "unexpected")
        XCTAssertEqual(StopClassification.user.rawValue, "user")
    }
}

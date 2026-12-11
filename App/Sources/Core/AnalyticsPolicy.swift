// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

nonisolated enum AnalyticsValue: Codable, Equatable, Sendable {
    case string(String), int(Int), bool(Bool), null

    init?(_ value: Any) {
        switch value {
        case let value as String: self = .string(value)
        case let value as Bool: self = .bool(value)
        case let value as Int: self = .int(value)
        case let value as NSNumber: self = .int(value.intValue)
        case is NSNull: self = .null
        default: return nil
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let value = try? c.decode(Bool.self) { self = .bool(value) }
        else if let value = try? c.decode(Int.self) { self = .int(value) }
        else { self = .string(try c.decode(String.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case let .string(value): try c.encode(value)
        case let .int(value): try c.encode(value)
        case let .bool(value): try c.encode(value)
        case .null: try c.encodeNil()
        }
    }
}

nonisolated enum AnalyticsPolicy {
    struct Config: Equatable, Sendable {
        let apiKey: String
        let captureURL: URL

        static func parse(apiKey: String?, host: String?) -> Self? {
            let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawHost = host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !key.isEmpty, !key.hasPrefix("$("), !rawHost.isEmpty, !rawHost.hasPrefix("$("),
                  var parts = URLComponents(string: rawHost), parts.scheme == "https",
                  parts.host != nil, parts.user == nil, parts.password == nil else { return nil }
            let basePath = parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            parts.path = basePath.isEmpty ? "/capture/" : "/\(basePath)/capture/"
            parts.query = nil
            parts.fragment = nil
            guard let url = parts.url else { return nil }
            return Self(apiKey: key, captureURL: url)
        }
    }

    enum Event: String, CaseIterable, Codable, Sendable {
        case appLaunched = "app_launched"
        case vmBootStarted = "vm_boot_started"
        case vmBootCompleted = "vm_boot_completed"
        case vmStopped = "vm_stopped"
        case vmMemorySteppedDown = "vm_memory_stepped_down"
        case memoryProbeFinished = "memory_probe_finished"
    }

    struct Context: Equatable, Sendable {
        var appVersion: String
        var appBuild: String
        var osMajor: String
        var deviceModelFamily: String
        var deviceRAMGB: Int
    }

    struct Capture: Codable, Equatable, Sendable {
        var apiKey: String
        var event: String
        var distinctID: String
        var properties: [String: AnalyticsValue]
        var timestamp: Date

        enum CodingKeys: String, CodingKey {
            case apiKey = "api_key", event, distinctID = "distinct_id", properties, timestamp
        }
    }

    static let commonPropertyNames: Set<String> = [
        "$process_person_profile", "$ip", "$geoip_disable", "app", "app_version", "app_build",
        "os_major", "device_model_family", "device_ram_gb",
    ]

    static let fixedUserAgent = "unkernel-ios-analytics/1"
    static let fixedAcceptLanguage = "en"

    static func allowedStringValues(event: Event, key: String) -> Set<String>? {
        switch key {
        case "distro": ["debian", "alpine"]
        case "classification": ["memory", "unexpected", "user"]
        case "phase": Set(GuestBootPhase.allCases.map(\.rawValue))
        case "reason" where event == .vmStopped:
            ["guest_exit", "user_stop", "web_process_terminated", "error"]
        case "reason" where event == .vmMemorySteppedDown:
            ["memory_evidence", "repeated_unexpected", "boot_failure", "probe"]
        default: nil
        }
    }

    static func eventPropertyNames(_ event: Event) -> Set<String> {
        switch event {
        case .appLaunched: []
        case .vmBootStarted: ["memory_mib", "jit_enabled", "distro", "device_ram_gb"]
        case .vmBootCompleted: ["memory_mib", "jit_enabled", "distro", "device_ram_gb", "boot_ms"]
        case .vmStopped: ["reason", "classification", "phase", "memory_mib", "jit_enabled", "seconds_since_ready"]
        case .vmMemorySteppedDown: ["from_mib", "to_mib", "reason"]
        case .memoryProbeFinished: ["reached_mib", "survived"]
        }
    }

    static func vmStoppedProperties(
        reason: String,
        classification: String,
        phase: String,
        memoryMiB: Int,
        jitEnabled: Bool,
        secondsSinceReady: Int?
    ) -> [String: Any] {
        var properties: [String: Any] = [
            "reason": reason, "classification": classification, "phase": phase,
            "memory_mib": memoryMiB, "jit_enabled": jitEnabled,
        ]
        if let secondsSinceReady { properties["seconds_since_ready"] = secondsSinceReady }
        return properties
    }

    static func makeCapture(
        config: Config,
        event: Event,
        distinctID: UUID,
        context: Context,
        properties supplied: [String: Any] = [:],
        timestamp: Date = Date()
    ) -> Capture {
        var properties: [String: AnalyticsValue] = [
            "$process_person_profile": .bool(false),
            "$ip": .null,
            "$geoip_disable": .bool(true),
            "app": .string("unkernel-ios"),
            "app_version": .string(context.appVersion),
            "app_build": .string(context.appBuild),
            "os_major": .string(context.osMajor),
            "device_model_family": .string(context.deviceModelFamily),
            "device_ram_gb": .int(context.deviceRAMGB),
        ]
        let allowed = eventPropertyNames(event)
        for (key, value) in supplied where allowed.contains(key) {
            if let values = allowedStringValues(event: event, key: key) {
                guard let string = value as? String, values.contains(string) else { continue }
            }
            if let value = AnalyticsValue(value) { properties[key] = value }
        }
        return Capture(apiKey: config.apiKey, event: event.rawValue, distinctID: distinctID.uuidString,
                       properties: properties, timestamp: timestamp)
    }

    static func body(for capture: Capture) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(capture)
    }

    static func shouldSend(config: Config?, shareUsageEvents: Bool) -> Bool {
        config != nil && shareUsageEvents
    }
}

/// Pure bounded FIFO used by the URLSession client and its tests.
struct AnalyticsEventQueue: Equatable, Sendable {
    static let capacity = 50
    private(set) var items: [Data] = []

    mutating func append(_ data: Data) {
        items.append(data)
        if items.count > Self.capacity { items.removeFirst(items.count - Self.capacity) }
    }

    mutating func popFirst() -> Data? {
        items.isEmpty ? nil : items.removeFirst()
    }
}

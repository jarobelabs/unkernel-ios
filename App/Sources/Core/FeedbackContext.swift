// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// The facts attached to a shake-to-report bug report (App/Sources/Telemetry).
/// Pure, so it is unit-tested; it never imports Sentry. Only app and machine
/// settings and the hardware model: no device name, no terminal text, no
/// VM log, nothing the user typed.
struct FeedbackContext: Equatable, Sendable {
    var selectedDistro: Distro
    /// The distro the running machine booted (nil before the first boot).
    var bootDistro: Distro?
    /// Settings' memory choice in MiB; nil = Auto.
    var memoryChoice: Int?
    /// The guest RAM the machine is running with (or will boot with).
    var effectiveMemoryMiB: Int
    var recoveryMiB: Int?
    var appVersion: String
    var buildNumber: String
    /// The hardware model identifier, e.g. "iPhone15,2" (never the device's name).
    var deviceModel: String
    var osVersion: String
    var idiom: MemoryPolicy.Idiom
    var physicalMemory: UInt64
    var unkernelVersion: String

    /// The keys sent as Sentry tags (searchable); everything goes in the context.
    static let tagKeys = ["distro", "memory_setting", "build_number", "device_model"]

    var values: [String: String] {
        [
            "distro": (bootDistro ?? selectedDistro).rawValue,
            "distro_selected": selectedDistro.rawValue,
            "distro_booted": bootDistro?.rawValue ?? "not booted",
            "memory_setting": memoryChoice.map(String.init) ?? "auto",
            "memory_effective_mib": String(effectiveMemoryMiB),
            "memory_recovery_mib": recoveryMiB.map(String.init) ?? "none",
            "build_number": buildNumber,
            "app_version": appVersion,
            "device_model": deviceModel,
            "os_version": osVersion,
            "idiom": idiom == .pad ? "pad" : "phone",
            "physical_memory_gib": String(format: "%.1f", Double(physicalMemory) / Double(1 << 30)),
            "unkernel_version": unkernelVersion,
        ]
    }

    var tags: [String: String] {
        values.filter { Self.tagKeys.contains($0.key) }
    }

    /// The hardware model identifier ("iPhone15,2", "iPad13,4"). The simulator
    /// reports the Mac's architecture, so it uses the simulated model instead.
    static func machineIdentifier(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let simulated = environment["SIMULATOR_MODEL_IDENTIFIER"], !simulated.isEmpty {
            return simulated
        }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

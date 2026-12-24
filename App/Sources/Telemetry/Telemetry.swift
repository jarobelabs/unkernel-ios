// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Sentry
import UIKit

/// The only code that talks to Sentry. Every option is set to match App Privacy scenario B:
/// Crash Data, Other Diagnostic Data and Other User Content (feedback the user chose to send),
/// none linked to the user, none used for tracking. The pure rules live in TelemetryPolicy.
///
/// Never pass terminal text, xterm buffer/serialize output, Log view lines, the data disk or
/// files from /data into anything here.
@MainActor
enum Telemetry {
    /// True once the SDK started (a DSN was built in). Debug, test and UI-test builds have none.
    private(set) static var isEnabled = false

    static func start(settings: AppSettings) {
        let dsn = (Bundle.main.object(forInfoDictionaryKey: "SentryDSN") as? String)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard !isEnabled, !dsn.isEmpty, !dsn.hasPrefix("$(") else { return }
        let crashReports = settings.shareCrashReports
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "0"
        let build = info["CFBundleVersion"] as? String ?? "0"

        SentrySDK.start { options in
            options.dsn = dsn
            options.releaseName = "dev.jarobe.unkernel@\(version)+\(build)"
            options.dist = build
            #if DEBUG
            options.environment = "debug"
            #else
            options.environment = "production"
            #endif

            // Linked to you / Device ID / Identifiers: none declared.
            options.sendDefaultPii = false              // no IP, device name or user fields
            options.enableAutoSessionTracking = false   // release-health sessions carry an installation id ("did")

            // Performance Data / Product Interaction: not declared.
            options.tracesSampleRate = 0
            options.enableAutoPerformanceTracing = false
            options.enableUIViewControllerTracing = false
            options.enableUserInteractionTracing = false
            options.enableNetworkTracking = false
            options.enableFileIOTracing = false
            options.enableCoreDataTracing = false
            options.enableAppHangTracking = false
            options.enableAppHangTrackingV2 = false
            // Profiling: profiling APIs are left unconfigured, so nothing is profiled.
            // Session Replay (Other User Content beyond what the user sends): off.
            options.sessionReplay.sessionSampleRate = 0
            options.sessionReplay.onErrorSampleRate = 0
            options.experimental.enableLogs = false

            // Other User Content: no automatic screenshots or view hierarchy (could show terminal text).
            options.attachScreenshot = false
            options.attachViewHierarchy = false
            // Browsing History / Other Diagnostic Data: no URLs or failed requests.
            options.enableNetworkBreadcrumbs = false
            options.enableCaptureFailedRequests = false
            // Only the app's own fixed breadcrumbs (TelemetryPolicy.Breadcrumb).
            options.enableAutoBreadcrumbTracking = false

            // Crash Data: only while "Share Crash Reports" is on (read at launch).
            options.enableCrashHandler = crashReports
            options.enableWatchdogTerminationTracking = crashReports

            // @Sendable: the SDK calls these on its own queues, not the main actor.
            options.beforeSend = { @Sendable event in
                Telemetry.scrub(event, crashReportsEnabled: crashReports)
            }
            options.beforeBreadcrumb = { @Sendable crumb in
                guard TelemetryPolicy.allowsBreadcrumb(category: crumb.category, message: crumb.message) else { return nil }
                crumb.data = TelemetryPolicy.sanitizeBreadcrumbData(crumb.data)
                return crumb
            }
        }
        isEnabled = true

        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { record(.memoryWarning, memory: memoryContextProvider?()) }
        }
    }

    /// Supplies the current guest configuration for memory-warning breadcrumbs (set by the app).
    static var memoryContextProvider: (() -> TelemetryPolicy.MemoryContext)?

    /// Adds one of the app's fixed breadcrumbs. Free text can't be passed in; `memory` adds
    /// only the numeric/enumerated MemoryContext values and also refreshes the `vm` context.
    static func record(_ breadcrumb: TelemetryPolicy.Breadcrumb, memory: TelemetryPolicy.MemoryContext? = nil) {
        guard isEnabled else { return }
        let crumb = Sentry.Breadcrumb(level: breadcrumb == .memoryWarning ? .warning : .info, category: breadcrumb.category)
        crumb.message = breadcrumb.message
        if let memory {
            crumb.data = memory.values
            updateMemoryContext(memory)
        }
        SentrySDK.addBreadcrumb(crumb)
    }

    /// Keeps the latest MemoryContext as the scope's `vm` context. The SDK persists the scope,
    /// so the next launch's WatchdogTermination event carries the last values before the kill.
    static func updateMemoryContext(_ memory: TelemetryPolicy.MemoryContext) {
        guard isEnabled else { return }
        let values = memory.values
        SentrySDK.configureScope { scope in scope.setContext(value: values, key: "vm") }
    }

    /// A fixed-name non-fatal event with numeric/enum diagnostics only. The
    /// TerminationRecord type cannot contain terminal or log contents.
    static func recordWebContentTermination(_ record: TerminationRecord) {
        guard isEnabled else { return }
        self.record(.webContentTerminated(record.classification.rawValue))
        let event = Event(level: .warning)
        event.message = SentryMessage(formatted: "webcontent_terminated")
        event.extra = [
            "classification": record.classification.rawValue,
            "phase": record.phase.rawValue,
            "memory_mib": record.memoryMiB,
            "jit_enabled": record.jitEnabled,
            "seconds_since_kernel_start": record.secondsSinceKernelStart ?? -1,
            "seconds_since_ready": record.secondsSinceReady ?? -1,
            "app_state": record.appState,
            "seconds_since_app_state_change": record.secondsSinceAppStateChange,
            "thermal_state": record.thermalState,
            "recent_memory_warning": record.memoryWarningInLast60Seconds,
            "app_available_memory_bytes": record.appAvailableMemoryBytes,
            "estimated_footprint_bytes": record.heartbeat?.estimatedFootprintBytes ?? -1,
            "guest_touched_bytes": record.heartbeat?.guestTouchedBytes ?? -1,
            "wasm_bytes": record.heartbeat?.wasmBytes ?? -1,
            "jit_bytes": record.heartbeat?.jitBytes ?? -1,
            "image_cache_bytes": record.heartbeat?.imageCacheBytes ?? -1,
            "xterm_pending_bytes": record.heartbeat?.xtermPendingBytes ?? -1,
        ]
        SentrySDK.capture(event: event)
    }

    /// Sends feedback the user wrote. Called only from the feedback sheet's Send button.
    /// The screenshot is attached only when selected in the report sheet.
    static func sendFeedback(message: String, screenshot: Data?, context: FeedbackContext) -> Bool {
        guard isEnabled, TelemetryPolicy.shouldSend(kind: .feedback, crashReportsEnabled: false) else {
            return false
        }
        let tags = context.tags
        // sentry-cocoa 8.57.3 does not run beforeSend for feedback (SentryClient.prepareEvent
        // skips it), and it fills user.id with an installation id whenever the scope has no
        // user. So scrub here instead: an empty User (no id, no fields) serializes to `{}` and
        // stops that fallback; it identifies nobody. Also drop the crash integration's
        // device_app_hash from the scope's app context.
        SentrySDK.configureScope { scope in
            scope.setUser(User())
            let contexts = scope.serialize()["context"] as? [String: Any]
            if var app = contexts?["app"] as? [String: Any] {
                for key in TelemetryPolicy.identifyingAppContextKeys { app.removeValue(forKey: key) }
                scope.setContext(value: app, key: "app")
            }
            if var device = contexts?["device"] as? [String: Any] {
                device["name"] = nil
                scope.setContext(value: device, key: "device")
            }
            scope.setContext(value: context.values, key: "unkernel")
            for (key, value) in tags { scope.setTag(value: value, key: key) }
        }
        defer {
            SentrySDK.configureScope { scope in
                scope.removeContext(key: "unkernel")
                for key in tags.keys { scope.removeTag(key: key) }
            }
        }

        let feedback = SentryFeedback(
            message: message,
            name: nil,
            email: nil,
            source: .custom,
            associatedEventId: nil,
            attachments: screenshot.map { [$0] }
        )
        SentrySDK.capture(feedback: feedback)
        return true
    }

    /// beforeSend: drops what the label doesn't declare and strips identifiers.
    nonisolated static func scrub(_ event: Event, crashReportsEnabled: Bool) -> Event? {
        let isCrash = event.level == .fatal
            || event.exceptions?.contains { $0.mechanism?.handled?.boolValue == false } == true
        let kind = TelemetryPolicy.kind(eventType: event.type, isCrash: isCrash)
        guard TelemetryPolicy.shouldSend(kind: kind, crashReportsEnabled: crashReportsEnabled) else { return nil }

        // The SDK fills user.id with an installation id when no user is set: remove it.
        event.user = TelemetryPolicy.sanitize(user: event.user)
        event.serverName = nil
        if var device = event.context?["device"] {
            device["name"] = nil
            event.context?["device"] = device
        }
        if var app = event.context?["app"] {
            for key in TelemetryPolicy.identifyingAppContextKeys { app.removeValue(forKey: key) }
            event.context?["app"] = app
        }
        event.breadcrumbs = event.breadcrumbs?.filter {
            TelemetryPolicy.allowsBreadcrumb(category: $0.category, message: $0.message)
        }
        event.breadcrumbs?.forEach { $0.data = TelemetryPolicy.sanitizeBreadcrumbData($0.data) }
        return event
    }
}

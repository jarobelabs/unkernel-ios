// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Sentry
import UIKit

/// Sentry: crash reports and shake-to-report user feedback (README, "Bug
/// reports"). Off unless the build has a DSN (only the TestFlight publish job
/// passes one, from the SENTRY_DSN repo secret) AND Settings → Send
/// Diagnostics is on. Every call is a no-op otherwise.
///
/// Privacy: no default PII, no IP address, no device name, no screenshots or
/// view hierarchies with errors, no network breadcrumbs, and no console/log
/// breadcrumbs (so VM log lines and terminal text never leave the device).
/// The only user identifier is AppSettings.installationID, a random UUID.
@MainActor
enum Telemetry {
    /// The DSN from Info.plist (SentryDSN = $(SENTRY_DSN)); nil when the build has none.
    static let dsn: String? = {
        let value = (Bundle.main.object(forInfoDictionaryKey: "SentryDSN") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty || value.hasPrefix("$(") ? nil : value
    }()

    /// Whether this build can send reports at all.
    static var isAvailable: Bool { dsn != nil }

    /// Whether the SDK is started (a DSN, and the user's consent).
    private(set) static var isRunning = false

    /// Starts or stops the SDK to match the user's Send Diagnostics setting.
    static func apply(enabled: Bool, installationID: String) {
        guard let dsn else { return }
        if enabled, !isRunning {
            start(dsn: dsn, installationID: installationID)
            isRunning = true
        } else if !enabled, isRunning {
            SentrySDK.close()
            isRunning = false
        }
    }

    private static func start(dsn: String, installationID: String) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        SentrySDK.start { options in
            options.dsn = dsn
            options.releaseName = "dev.jarobe.unkernel@\(version)+\(build)"
            options.dist = build
            #if DEBUG
            options.environment = "debug"
            #else
            options.environment = "production"
            #endif
            options.sendDefaultPii = false
            options.attachScreenshot = false
            options.attachViewHierarchy = false
            options.enableCaptureFailedRequests = false
            options.enableNetworkBreadcrumbs = false
            options.maxBreadcrumbs = 30
            // configureUserFeedback is left unset: no SDK feedback widget and
            // no SDK shake gesture; the app's own sheet (BugReportView) is the UI.
            options.beforeBreadcrumb = { crumb in
                Telemetry.keeps(crumb) ? crumb : nil
            }
            options.beforeSend = { event in
                Telemetry.scrub(event)
            }
        }
        SentrySDK.setUser(User(userId: installationID))
    }

    /// Breadcrumb categories that can carry console output or log text.
    nonisolated private static let droppedCategories: Set<String> = ["console", "log", "logger", "debug"]

    nonisolated private static func keeps(_ crumb: Breadcrumb) -> Bool {
        !droppedCategories.contains(crumb.category.lowercased()) && crumb.type?.lowercased() != "debug"
    }

    nonisolated private static func scrub(_ event: Event) -> Event {
        event.breadcrumbs = event.breadcrumbs?.filter(keeps)
        event.serverName = nil
        if var device = event.context?["device"] {
            device["name"] = nil
            event.context?["device"] = device
        }
        if let user = event.user {
            user.ipAddress = nil
            user.email = nil
            user.username = nil
            user.name = nil
        }
        return event
    }

    /// Sends a user feedback report. `screenshot` is PNG data (the SDK labels
    /// the feedback's screenshot attachment image/png), sent only if the user
    /// left Include Screenshot on. Returns false if nothing could be sent.
    @discardableResult
    static func sendFeedback(message: String, screenshot: Data?, context: FeedbackContext) -> Bool {
        guard isRunning else { return false }
        let values = context.values
        let tags = context.tags
        SentrySDK.configureScope { scope in
            scope.setContext(value: values, key: "unkernel")
            for (key, value) in tags { scope.setTag(value: value, key: key) }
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
}

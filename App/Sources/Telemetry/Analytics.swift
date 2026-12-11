// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import UIKit

/// Minimal anonymous PostHog capture client. It deliberately has no persisted
/// identifier or queue: the launch UUID and at most 50 pending events live only
/// in memory. Event/property filtering happens in AnalyticsPolicy.
@MainActor
enum Analytics {
    private static var config: AnalyticsPolicy.Config?
    private static weak var settings: AppSettings?
    private static var context: AnalyticsPolicy.Context?
    private static let launchID = UUID()
    /// Nil until valid configuration accepts its first event. Invalid/empty
    /// configuration therefore creates neither a queue nor a URLSession.
    private static var queue: AnalyticsEventQueue?
    private static var sending = false
    private static var session: URLSession?

    static func start(settings: AppSettings) {
        guard config == nil else { return }
        let parsed = AnalyticsPolicy.Config.parse(
            apiKey: Bundle.main.object(forInfoDictionaryKey: "PostHogAPIKey") as? String,
            host: Bundle.main.object(forInfoDictionaryKey: "PostHogHost") as? String
        )
        guard let parsed else { return } // complete no-op: no session and no queue work
        config = parsed
        self.settings = settings
        let info = Bundle.main.infoDictionary ?? [:]
        let family = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        context = AnalyticsPolicy.Context(
            appVersion: info["CFBundleShortVersionString"] as? String ?? "0",
            appBuild: info["CFBundleVersion"] as? String ?? "0",
            osMajor: UIDevice.current.systemVersion.split(separator: ".").first.map(String.init) ?? "0",
            deviceModelFamily: family,
            deviceRAMGB: Int((Double(ProcessInfo.processInfo.physicalMemory) / Double(1 << 30)).rounded())
        )
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5
        cfg.timeoutIntervalForResource = 8
        cfg.waitsForConnectivity = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        cfg.httpAdditionalHeaders = [
            "User-Agent": AnalyticsPolicy.fixedUserAgent,
            "Accept-Language": AnalyticsPolicy.fixedAcceptLanguage,
        ]
        session = URLSession(configuration: cfg)
        send(.appLaunched)
    }

    static func send(_ event: AnalyticsPolicy.Event, properties: [String: Any] = [:]) {
        guard let config, let context, let settings,
              AnalyticsPolicy.shouldSend(config: config, shareUsageEvents: settings.shareUsageEvents),
              let body = try? AnalyticsPolicy.body(for: AnalyticsPolicy.makeCapture(
                config: config, event: event, distinctID: launchID, context: context, properties: properties
              )) else { return }
        var pending = queue ?? AnalyticsEventQueue()
        pending.append(body)
        queue = pending
        drain()
    }

    private static func drain() {
        guard !sending, let config, let session, let settings, settings.shareUsageEvents,
              var pending = queue, let body = pending.popFirst() else { return }
        queue = pending
        sending = true
        var request = URLRequest(url: config.captureURL, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(AnalyticsPolicy.fixedUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(AnalyticsPolicy.fixedAcceptLanguage, forHTTPHeaderField: "Accept-Language")
        session.dataTask(with: request) { _, _, _ in
            Task { @MainActor in
                sending = false
                // Opt-out is checked again between every queued request.
                guard Analytics.settings?.shareUsageEvents == true else {
                    queue = nil
                    return
                }
                drain()
            }
        }.resume()
    }
}

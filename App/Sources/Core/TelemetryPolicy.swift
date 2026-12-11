// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// What may leave the device through Sentry, decided without importing Sentry so it can be
/// unit-tested. It mirrors App Privacy scenario B: Crash Data, Other Diagnostic Data and
/// Other User Content, none linked to the user and none used for tracking.
/// Nonisolated: the SDK calls its hooks on background queues.
nonisolated enum TelemetryPolicy {
    /// The kinds of payload the SDK can produce.
    nonisolated enum Kind: CaseIterable, Sendable {
        case crash, error, feedback, transaction, session, replay, profile, log
    }

    /// Feedback is sent only because the user tapped Send, so the crash toggle doesn't gate it.
    /// Crashes and errors follow the toggle. Performance, sessions, replays, profiles and logs
    /// are not declared on the label, so they are never sent.
    static func shouldSend(kind: Kind, crashReportsEnabled: Bool) -> Bool {
        switch kind {
        case .feedback: true
        case .crash, .error: crashReportsEnabled
        case .transaction, .session, .replay, .profile, .log: false
        }
    }

    /// Maps a Sentry event `type` ("feedback", "transaction", nil for errors) and whether it
    /// carries a crash (unhandled) exception to a kind.
    static func kind(eventType: String?, isCrash: Bool) -> Kind {
        switch eventType {
        case "feedback", "user_report": .feedback
        case "transaction": .transaction
        case "replay_event", "replay_video": .replay
        case "profile", "profile_chunk": .profile
        case "session": .session
        case "log": .log
        default: isCrash ? .crash : .error
        }
    }

    /// The only breadcrumbs the app records. Each has a fixed category and a fixed message, so
    /// no terminal text, log line, keyboard input or file from /data can reach an event.
    nonisolated enum Breadcrumb: Equatable, Sendable {
        case appLifecycle(String)
        case memoryWarning
        case vmState(String)
        case webContentTerminated(String)

        var category: String {
            switch self {
            case .appLifecycle: "app.lifecycle"
            case .memoryWarning: "device.memory"
            case .vmState: "vm.state"
            case .webContentTerminated: "webcontent.terminated"
            }
        }

        var message: String {
            switch self {
            case let .appLifecycle(state): Self.fixed(state, from: TelemetryPolicy.lifecycleStates)
            case .memoryWarning: "memory warning"
            case let .vmState(state): Self.fixed(state, from: TelemetryPolicy.vmStates)
            case let .webContentTerminated(classification): Self.fixed(classification, from: ["memory", "unexpected"])
            }
        }

        private static func fixed(_ value: String, from allowed: Set<String>) -> String {
            allowed.contains(value) ? value : "other"
        }
    }

    static let lifecycleStates: Set<String> = ["active", "inactive", "background"]
    static let vmStates: Set<String> = ["starting", "booting", "running", "halted", "failed", "memoryStopped", "unsupported"]

    static let allowedBreadcrumbCategories: Set<String> = ["app.lifecycle", "device.memory", "vm.state", "webcontent.terminated"]

    /// A breadcrumb may be kept only if its category is allowlisted and its message is one of
    /// the fixed strings the app itself produces.
    static func allowsBreadcrumb(category: String, message: String?) -> Bool {
        guard allowedBreadcrumbCategories.contains(category) else { return false }
        let allowedMessages: Set<String> = switch category {
        case "app.lifecycle": lifecycleStates.union(["other"])
        case "device.memory": ["memory warning"]
        case "webcontent.terminated": ["memory", "unexpected", "other"]
        default: vmStates.union(["other"])
        }
        return message.map(allowedMessages.contains) ?? false
    }

    /// The label says nothing is linked to the user, so events never carry a user object.
    static func sanitize<User>(user: User?) -> User? { nil }

    /// App-context keys the SDK adds that identify the installation (Device ID is not declared).
    static let identifyingAppContextKeys: [String] = ["device_app_hash"]
}

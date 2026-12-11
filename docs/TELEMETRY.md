# Telemetry, crash reports and privacy

Related: [Architecture](ARCHITECTURE.md) · [App Store](APP_STORE.md) · [Releasing](RELEASING.md)

## Overview

| Channel | State in `main` | Notes |
| --- | --- | --- |
| Sentry crash reports and diagnostics | Implemented (`App/Sources/Telemetry/Telemetry.swift`, policy in `Core/TelemetryPolicy.swift`) | Off unless a DSN is built in |
| Shake to report a bug (Sentry user feedback) | Implemented (`RageShake.swift`, `BugReportView.swift`, `Core/FeedbackContext.swift`) | Needs the DSN too |
| PostHog product events | **Planned, not in the code yet** (no PostHog dependency or call exists in the repo as of this writing) | See "Planned: PostHog" |

## Secrets and how they reach the app

Names only. Values live in GitHub Actions repository secrets and are never
committed, logged or written into `project.yml`.

| Secret | Used by | Effect |
| --- | --- | --- |
| `SENTRY_DSN` | `publish` job, archive step only; becomes `SentryDSN` in `Info.plist` through the `SENTRY_DSN` build setting (empty in `project.yml`) | If unset, the build still ships (with a CI warning) but crash reports and shake-to-report are off |
| `POSTHOG_API_KEY`, `POSTHOG_HOST` | Reserved for PostHog events (not yet read by any workflow step or code) | Planned |

Local, simulator, unit-test and UI-test builds have an empty DSN, so the SDK
never starts and nothing is sent.

## Sentry configuration and the App Privacy label

The App Privacy label (scenario B) declares exactly three data types, **all not
linked to the user and not used for tracking**: Crash Data, Other Diagnostic
Data, and Other User Content (feedback the user chooses to send).
`App/PrivacyInfo.xcprivacy` lists the same three (a unit test checks it), plus
UserDefaults with reason `CA92.1`. Sentry ships its own manifest for its
required-reason APIs. If the label changes, change the manifest, the test and
`Telemetry.swift` together.

Sentry (`sentry-cocoa`, pinned exactly in `project.yml`, core `Sentry` product
only) is configured in `App/Sources/Telemetry/Telemetry.swift`. The decisions
that can be tested live in `App/Sources/Core/TelemetryPolicy.swift`.

| Option | Value | Why (label) |
| --- | --- | --- |
| DSN | `SentryDSN = $(SENTRY_DSN)` in Info.plist, empty by default | Only CI's archive step sets `SENTRY_DSN` (repository secret, project `unkernel-ios`). With no DSN the SDK never starts, so local, test and UI-test builds send nothing |
| `sendDefaultPii` | `false` | No IP, device name or user fields |
| user | never set from app data; `beforeSend` sets `event.user = nil` | The SDK otherwise adds an installation id as `user.id` (Device ID / Identifiers are not declared) |
| `device_app_hash` | removed from the app context | Per-installation hash |
| `enableAutoSessionTracking` | `false` | Release-health sessions carry an installation id (`did`) |
| `tracesSampleRate`, auto-performance, UIViewController, user-interaction, network, file I/O, Core Data tracing | `0` / `false` | Performance Data is not declared |
| profiling | not configured | Performance Data |
| `sessionReplay` session / on-error rate | `0` / `0` | Replays could show terminal text |
| `enableAppHangTracking` | `false` | Not declared |
| `attachScreenshot`, `attachViewHierarchy` | `false` | Automatic screenshots could show terminal text |
| `enableNetworkBreadcrumbs`, `enableCaptureFailedRequests` | `false` | No URLs (Browsing History) |
| `enableAutoBreadcrumbTracking` | `false` | Only the app's fixed breadcrumbs: app lifecycle, memory warning, VM state (allowlisted again in `beforeBreadcrumb` and `beforeSend`) |
| logs | off (SDK default, never enabled) | Not declared |
| `enableCrashHandler`, `enableWatchdogTerminationTracking` | Settings › Privacy › **Share Crash Reports** (default on, applies at next launch) | Crash Data, opt-out |

Nothing from the terminal (scrollback, xterm serialize output, keyboard input),
the Log view, the data disk or `/data` is collected automatically.

**Feedback.** A shake opens **Report a Bug**, including over Settings. A
description is required. The in-memory screenshot preview can show terminal
contents. It is attached as Other User Content only when the user selects
**Include Screenshot** and taps **Send**. Cancel discards the draft. Feedback
remains available with Share Crash Reports off. The report carries app and
build versions, distro and memory settings, hardware model, OS version, and
the other diagnostic fields defined in `FeedbackContext`. It carries no
installation ID, name or email.

**Server side.** Keep **Prevent storing of IP addresses** enabled for the
`jarobe/unkernel-ios` Sentry project.

## Planned: PostHog

The owner asked on 2026-12-10 for PostHog events, and the repository secrets
`POSTHOG_API_KEY` and `POSTHOG_HOST` exist. The intended scope, as requested of SWE,
is events for boot, VM stop and memory step-down, with **no device
identifiers and no IP addresses**. None of this is implemented, so nothing in
the app calls PostHog today.

Before it ships, all of these have to change together, because the App Store
privacy label is a promise about what the build collects:

1. the PostHog integration and its event allowlist in code;
2. `App/PrivacyInfo.xcprivacy` (new data types such as Product Interaction
   would have to be declared, and a unit test pins the current three);
3. the App Store Connect App Privacy answers and the published privacy policy
   (`/workspace/unkernel-appstore/privacy-policy.md` draft, JAR-332);
4. the CI step that injects the key and host at archive time.

Never put terminal text, scrollback, `/data` contents or hostnames typed in
the guest into an event.

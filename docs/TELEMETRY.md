# Telemetry, crash reports and privacy

Related: [Architecture](ARCHITECTURE.md) · [App Store](APP_STORE.md) · [Releasing](RELEASING.md)

## Overview

| Channel | State in `main` | Notes |
| --- | --- | --- |
| Sentry crash reports and diagnostics | Implemented (`App/Sources/Telemetry/Telemetry.swift`, policy in `Core/TelemetryPolicy.swift`) | Off unless a DSN is built in |
| Shake to report a bug (Sentry user feedback) | Implemented (`RageShake.swift`, `BugReportView.swift`, `Core/FeedbackContext.swift`) | Needs the DSN too |
| PostHog anonymous product events | Implemented without an SDK (`Telemetry/Analytics.swift`, policy in `Core/AnalyticsPolicy.swift`) | Off unless key and valid HTTPS host are built in; Settings opt-out |

## Secrets and how they reach the app

Names only. Values live in GitHub Actions repository secrets and are never
committed, logged or written into `project.yml`.

| Secret | Used by | Effect |
| --- | --- | --- |
| `SENTRY_DSN` | `publish` job, archive step only; becomes `SentryDSN` in `Info.plist` through the `SENTRY_DSN` build setting (empty in `project.yml`) | If unset, the build still ships (with a CI warning) but crash reports and shake-to-report are off |
| `POSTHOG_API_KEY`, `POSTHOG_HOST` | `publish` archive step only; become `PostHogAPIKey` and `PostHogHost` through empty-by-default build settings | If either is unset/invalid, product analytics is a complete no-op and CI warns without printing values |

Local, simulator, unit-test and UI-test builds have empty telemetry settings,
so neither Sentry nor product analytics starts and nothing is sent.

## Sentry configuration and the App Privacy label

The Sentry portion of the App Privacy declaration has three data types, **all
not linked to the user and not used for tracking**: Crash Data, Other Diagnostic
Data, and Other User Content (feedback the user chooses to send). The app
privacy manifest also has Product Interaction for PostHog Analytics, described
below, plus UserDefaults with reason `CA92.1`. Unit tests pin all four entries.
Sentry ships its own manifest for its required-reason APIs.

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
| `enableAutoBreadcrumbTracking` | `false` | Only the app's fixed breadcrumbs: app lifecycle, memory warning, VM state, boot phase (allowlisted again in `beforeBreadcrumb` and `beforeSend`) |
| breadcrumb data and `vm` context | `TelemetryPolicy.MemoryContext` only, re-filtered by `sanitizeBreadcrumbData` | Other Diagnostic Data: the app process's `phys_footprint` and `os_proc_available_memory()` in MB, guest MiB, distro, JIT on/off, boot phase, guest touched and estimated WebContent MB. Numbers and fixed words only |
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

## PostHog anonymous product events

There is no PostHog SDK or new dependency. `Analytics.swift` sends the capture
JSON shape directly to `<POSTHOG_HOST>/capture/` with an ephemeral `URLSession`,
short timeouts and a 50-event in-memory FIFO (oldest dropped). If the key is
empty, the host is empty, or the host is not a valid HTTPS URL, Analytics makes
no session, queue, or request. The archive workflow injects both repository
secrets and emits only an unset warning; it never echoes either value.

`distinct_id` is a random UUID created per app launch and never persisted. No
IDFA, IDFV, device ID, exact hardware model, IP address, person profile, host,
URL, path, log/error message, terminal input/output, scrollback, or `/data`
content is allowed. Every event contains only:

- `$process_person_profile: false`, `$ip: null`, `$geoip_disable: true`;
- `app: "unkernel-ios"`, app version/build, OS major;
- device family (`iPad` or `iPhone`) and physical RAM rounded to whole GB.

The exact event allowlist is `app_launched`, `vm_boot_started`,
`vm_boot_completed` (the separate `guestReady` signal), `vm_stopped`,
`vm_memory_stepped_down`, and `memory_probe_finished`. Their extra properties
are the documented numeric/boolean enums in `AnalyticsPolicy`; unknown keys are
dropped. `vm_stopped.classification` is `memory`, `unexpected`, or `user`, and
its reason is one of `guest_exit`, `user_stop`, `web_process_terminated`, or
`error`.

The analytics session uses a fixed `User-Agent` and `Accept-Language`, accepts
no cookies, and sends no cookie storage. In the PostHog project, also enable
**Discard client IP data**; payloads already set `$ip: null` and disable GeoIP,
but the project setting prevents ingestion infrastructure from retaining the
transport address.

Settings › Privacy › **Share anonymous usage events** defaults on. It is checked
when an event is queued and again before each network request; turning it off
drops pending events and sends nothing further. The footer says there are no
identifiers, no IP address, and no terminal content.

### App Store Connect App Privacy answers

Record these answers in App Store Connect before the next App Review submission.
The app privacy manifest and its unit test use the same purposes.

| Data type | Linked to the user | Used for tracking | Purposes | Source |
| --- | --- | --- | --- | --- |
| Crash Data | No | No | App Functionality | Sentry crash reports |
| Other Diagnostic Data | No | No | App Functionality, Analytics | Sentry diagnostic context and PostHog device RAM (`device_ram_gb`), guest memory size (`memory_mib`), JIT flag (`jit_enabled`), and boot time to the guest-ready signal (`boot_ms`) |
| Product Interaction | No | No | Analytics | PostHog product events |
| Other User Content | No | No | App Functionality | User-submitted bug report and optional screenshot |

The published policy is `site/privacy.html`, served at
<https://unkernel.jarobe.dev/privacy>. It already describes the PostHog events and
the Sentry reports and both opt-outs. Update it in the same change whenever
what the app sends changes. The App Store Connect answers are in
[APP_STORE.md](APP_STORE.md#app-privacy-answers-build-28-and-later).

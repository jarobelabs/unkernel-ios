# App Store readiness

Status as of 2026-12-10. **Nothing has been submitted to App Review**, and
nothing may be submitted without the owner's explicit yes. Distribution today
is TestFlight Internal only.

Related: [Releasing](RELEASING.md) · [Telemetry](TELEMETRY.md) · [Licensing](LICENSING.md) · [Pre-public checklist](pre-public-checklist.md)

## Identifiers

| | |
| --- | --- |
| App name | Unkernel |
| Bundle ID | `dev.jarobe.unkernel` |
| App Store Connect app ID | `6845339776` |
| Team | Patrick Shuff (personal team), `93ULHT2WRG` |
| Category | Developer Tools (`public.app-category.developer-tools`) |
| Devices | iPhone and iPad (`TARGETED_DEVICE_FAMILY` 1,2); no entitlements, no App Groups |

## Decisions already made

| Decision | Outcome |
| --- | --- |
| Minimum OS | iOS / iPadOS 27.0 (JSPI). Not yet in the code: PR 3 / JAR-328 raises the deployment target from 17.0 and needs Xcode 27 on the Mac mini |
| Price | Free, no in-app purchases |
| Seller and copyright | Personal team "Patrick Shuff"; copyright "2026 Patrick Shuff" |
| License of the app's own code | GPL-2.0-or-later (see [LICENSING.md](LICENSING.md)) |
| Sentry and rage shake | Ship in 1.0, so App Privacy "scenario B" applies (see [TELEMETRY.md](TELEMETRY.md)) |
| Privacy, support and marketing URLs | `https://unkernel.jarobe.dev`, `/privacy`, `/support` |
| Age rating | 16+ (Unrestricted Web Access = Yes), set in App Store Connect on 2026-12-10 |
| Availability | Everywhere except China mainland (174 regions) |
| Repository | Private during TestFlight, public before the App Store release (GPL source requirement) |

## What is still open

| Item | State | Ref |
| --- | --- | --- |
| Privacy and support pages at `unkernel.jarobe.dev` | **Live (2026-12-10).** `/`, `/privacy` and `/support` return HTTP 200 over HTTPS. Source is `site/` (Vercel project `unkernel-site`, see [site/README.md](../site/README.md)). The privacy policy covers PostHog product analytics, Sentry crash and diagnostic data and the opt-outs. Still to do: enter the URLs in App Store Connect | JAR-332 (Done) |
| iOS 27 deployment target and Xcode 27 | PR 3 open; blocked on Xcode 27 on the Mac mini | JAR-328 (Backlog) |
| Export compliance | On 2026-12-10, Patrick classified Unkernel as mass-market `5D992.c` because the bundled Debian and Alpine images contain TLS, SSH and GPG libraries. `Info.plist` deliberately omits `ITSAppUsesNonExemptEncryption`: App Store Connect has no encryption documentation or compliance code on file yet, and declaring `true` without `ITSEncryptionExportComplianceCode` makes TestFlight reject the upload (error 90592). Export compliance is answered in App Store Connect instead | JAR-330 |
| Privacy manifest | `App/PrivacyInfo.xcprivacy` is in `main`; PR 11 (add the privacy manifest) is still open | JAR-325 (In Progress) |
| iPad boot reliability | The VM is killed on an M2 iPad even at 256 MiB; no proof the app boots reliably on an iPad and iPhone yet. App Review rejects for crashes (2.1) | JAR-342 (In Progress) |
| Screenshots | Capture script is merged; it needs Xcode 27 with an iOS 27 simulator runtime, which the Mac mini does not have yet | JAR-331 (Done) / JAR-328 |
| First-launch distro chooser and multiple machines | Not in `main` (PR 13 open for multiple machines). The App Store description has a "safe variant" without them | JAR-318, JAR-319 |
| App Privacy answers and privacy URL in App Store Connect | Not entered. The final answers for build 28 (PostHog Product Interaction, Sentry Crash Data, Other Diagnostic Data, Other User Content; nothing linked, no tracking) are in the "App Privacy answers" section below | |
| Content Rights, DSA trader status | Not entered | |
| Source-offer contact address, custom EULA, public date of the repository | Open, owner's decisions (see [pre-public-checklist.md](pre-public-checklist.md)) | JAR-326 |
| Files in the images that belong to no package (`glimmer`, `xwayland-satellite`, unkernel's scripts) | Need an answer from unkernel upstream before release | JAR-326 |
| Whether to contact the unkernel author (pithings) | Open | |
| A real-device pass | Links open Safari, long-press selection, shake opens bug report, M2 iPad boots Debian and Alpine | owner |

The release-readiness drafts (description, keywords, age-rating answers,
privacy policy, review notes and the audit checklist) are kept on the
box at `/workspace/unkernel-appstore/` (`listing.md`, `review-notes.md`,
`privacy-policy.md`, `checklist.md`) and mirrored in Notion. They are drafts,
not repository files. The final privacy policy text is published with the site
in JAR-332.

## App Review notes (guideline 2.5.2)

The app's own code, the kernel and both distro images are in the bundle;
nothing the app or its web view runs natively or as page script is downloaded.
With the network on, the guest Linux can download packages from Debian's or
Alpine's mirrors (`apt`, `apk`, including the images' built-in
"command not found → install" helper). Those packages are aarch64 Linux
binaries that execute only inside the WebAssembly virtual machine, interpreted
by the kernel's emulator. They never run as native iOS code and cannot call
iOS APIs. The Network toggle in Settings keeps the machine fully offline.

Settings > About links to the Privacy Policy, Support and App Source Code
(URLs in `App/Sources/Core/AppLinks.swift`). Before submitting, check that each
returns HTTP 200.

## Review risks to keep in mind

- **2.5.2 (executable code).** Packages are installed at runtime by the guest.
  The argument is that they only run inside the WebAssembly virtual machine and
  never as native iOS code. Comparable apps that have shipped: iSH, a-Shell and
  UTM SE. This is a risk, not a guarantee.
- **GPL and the App Store.** The app's own code carries an additional
  permission for App Store distribution, but it cannot cover the kernel or
  other third-party GPL/LGPL components; a public repository and the written
  source offer (`SOURCE-OFFER.md`) are the mitigation. Not legal advice.
- **Accuracy (2.3.1).** Do not claim "full Linux", Docker, root access, native
  speed or multiple cores. It is a single-CPU emulated VM.
- **Crashes (2.1).** See the iPad boot item above.

## Submission checklist

Do not submit until each is true, and only after the owner says yes:

1. A build containing the Linear fixes, built on the iOS 27 SDK, is in TestFlight.
2. The app is shown to boot reliably on a real iPad and iPhone.
3. `https://unkernel.jarobe.dev/`, `/privacy` and `/support` return HTTP 200 (verified 2026-12-10); the source link returns 200 once the repo is public.
4. Screenshots (iPhone 6.9" and iPad 13") are uploaded.
5. App Privacy and the privacy URL match `PrivacyInfo.xcprivacy` and Sentry settings.
6. Content Rights and export compliance are answered.
7. The repository has a `LICENSE` and is public.

## App Privacy answers (build 28 and later)

Enter these in App Store Connect › App Privacy. They match
`App/PrivacyInfo.xcprivacy`, [TELEMETRY.md](TELEMETRY.md) and the published
[privacy policy](https://unkernel.jarobe.dev/privacy). Privacy Policy URL:
`https://unkernel.jarobe.dev/privacy`.

- **Do you or your third-party partners collect data from this app?** Yes.
- **Tracking:** No data type is used for tracking. No tracking domains, no ATT prompt.
- **Linked to the user:** No, for every data type below (no account, no user id,
  no device id, Sentry user cleared, PostHog id random per launch and never saved).

| Category | Data type | Linked | Tracking | Purposes | Source |
| --- | --- | --- | --- | --- | --- |
| Usage Data | Product Interaction | No | No | Analytics | PostHog events (app launched, VM boot started, completed, stopped) |
| Diagnostics | Crash Data | No | No | App Functionality | Sentry crash reports |
| Diagnostics | Other Diagnostic Data | No | No | App Functionality, Analytics | Sentry context (model identifier, OS version, memory and distro settings); PostHog memory size, JIT flag, boot time, device RAM |
| User Content | Other User Content | No | No | App Functionality | Shake-to-report text and optional screenshot, only when the user taps Send |

Not collected: Contact Info, Health and Fitness, Financial Info, Location,
Sensitive Info, Contacts, Browsing History, Search History, Identifiers (User ID,
Device ID), Purchases, Performance Data, Other Data, Photos or Videos, Audio.

Follow-up for the manifest: `PrivacyInfo.xcprivacy` declares Other Diagnostic Data
for App Functionality only. PostHog also sends device RAM, memory size, JIT flag
and boot time, so add the `Analytics` purpose there (and in its unit test) to
match the App Store Connect answer above.

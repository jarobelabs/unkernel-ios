# Unkernel for iPhone and iPad

A native iOS / iPadOS app that boots a real Linux kernel, compiled to
WebAssembly, to a Debian 13 (default) or Alpine 3.24 shell, with real network
access through the device's own sockets, or fully offline if you switch the
network off. It is [unkernel.dev](https://unkernel.dev) in a native shell: the
[`unkernel`](https://github.com/pithings/unkernel) SDK and kernel run in a
`WKWebView` and an [xterm.js](https://xtermjs.org) terminal, served from the app
bundle through an `unkernel://` URL scheme. SwiftUI provides the native parts:
keyboard bar, settings, licenses and the screen shown on unsupported iOS
versions.

> **Requires iOS / iPadOS 27.** unkernel needs WebAssembly JSPI
> (`WebAssembly.Suspending` / `WebAssembly.promising`), which WebKit ships
> starting with Safari 27. Older versions show a "Requires iOS 27 or later"
> screen listing what `checkSupport()` found missing. **Today's `main` still
> has deployment target iOS 17.0**, so the app installs on older devices and
> explains itself. The change to 27.0 is [PR 3](https://github.com/jarobelabs/unkernel-ios/pull/3)
> (JAR-328), blocked until Xcode 27 is installed on the CI Mac mini.

## Status

| | |
| --- | --- |
| Distribution | TestFlight, Internal Testers only. **Not submitted to App Review** |
| Version / build | `1.0.0`; the build number is the commit count of `main` (build 23 confirmed on TestFlight, build 24 the latest known) |
| Bundle ID | `dev.jarobe.unkernel` |
| App Store Connect app ID | `6845339776` |
| Team | Patrick Shuff (personal team), `93ULHT2WRG` |
| Repository | `jarobelabs/unkernel-ios`, private until just before the App Store release |
| License | GPL-2.0-or-later for the app's own code ([details](docs/LICENSING.md)) |
| Tracking | Linear team `JAR`, issues JAR-317 to JAR-342 |

**Known issue (JAR-342, in progress).** On an M2 iPad the VM is stopped by iOS
even at 256 MiB of guest RAM, so the memory step-down shipped in build 23 does
not fix it. The cause is not established. Details and the plan are in
[docs/MEMORY.md](docs/MEMORY.md). **App Store readiness** is in
[docs/APP_STORE.md](docs/APP_STORE.md).

## Features

What is in `main` (each item is documented where linked):

- **Real Linux, offline.** Debian 13 with `apt` is the default, and Alpine 3.24
  is selectable in Settings › Distribution (applies at the next restart). Both
  images, the kernel and the web build are bundled, so the app works fully
  offline. About 95 to 100 MB installed.
- **Real TCP networking** from the device's own sockets (Network.framework),
  with real DNS, half-close, `ssh`, `https`, `apt` and `git` to anything the
  device can reach. No relay or proxy. No UDP, ICMP or inbound connections.
  A Network toggle in Settings keeps the machine fully offline.
- **Install on first use.** The images' command-not-found helper installs
  missing programs (for example `ssh` installs `openssh-client`).
- **Persistent disk.** The root file system's changes and `/data` survive
  restarts (IndexedDB). Settings can turn persistence off or erase it.
- **Memory scaling and auto-restart.** Guest RAM is chosen per device
  (iPhone 256 MiB to 1 GiB, iPad 256 to 512 MiB, adjustable in Settings), and
  if iOS kills the web content process the app steps down and restarts, restoring
  the recent terminal text. See [docs/MEMORY.md](docs/MEMORY.md).
- **Copy and paste** with touch selection (long press, drag, edit menu), a bar
  paste button, hardware-keyboard shortcuts and bracketed-paste sanitising
  (`code#state` keeps its `#`).
- **Tappable links**, including URLs a TUI breaks across rows. They open in an
  in-app Safari sheet.
- **Keyboard bar:** esc, tab, sticky ctrl, arrows with hold-to-repeat, `| ~ / -`,
  Select, Copy, Paste and hide keyboard.
- **11 pt default terminal font** (9 to 28, saved in UserDefaults).
- **Shake to report a bug** with an optional screenshot, filed as Sentry user
  feedback. Crash reports are opt-out in Settings › Privacy. Both need a DSN
  built in ([docs/TELEMETRY.md](docs/TELEMETRY.md)).
- **Acknowledgements** in Settings: the app's license, written source offer,
  kernel, SDK and xterm notices, and a searchable package list for each distro.
- **In-app links** to the Privacy Policy and Support pages (planned for
  `unkernel.jarobe.dev`, not live yet) and to the source.

In progress, not in `main`: multiple machines
([PR 13](https://github.com/jarobelabs/unkernel-ios/pull/13), JAR-319), the first-launch
Debian/Alpine chooser (JAR-318), a privacy-manifest update
([PR 11](https://github.com/jarobelabs/unkernel-ios/pull/11), JAR-325), and a
fix for the iPad memory behaviour (JAR-342). Planned USB serial work
(DriverKit, `lsusb`, `esptool`; JAR-338 to JAR-341) is exploratory.

## Repository layout

| Path | What |
| --- | --- |
| `App/Sources/` | Swift: `UnkernelApp`, `Views/` (SwiftUI), `Web/` (web view, scheme handler, VM controller, native network), `Telemetry/` (Sentry, shake to report), `Core/` (pure logic, unit-tested) |
| `App/PrivacyInfo.xcprivacy` | Privacy manifest matching the App Store Connect App Privacy label |
| `App/Web/` | **Built, committed** web bundle served to the web view: `index.html`, `app.js`, `app.css`, `unkernel.wasm` (kernel), `alpine.erofs` (4 MB), `build-info.json`, `SHA256SUMS`; plus **`debian.erofs` (78 MB, gitignored, fetched by `Scripts/fetch-distros.sh`)** |
| `App/Resources/Licenses/` | License texts shown in Acknowledgements, copies of `LICENSE` and `SOURCE-OFFER.md`, and the package manifests `debian-13-packages.tsv` / `alpine-3.24-packages.tsv` |
| `web/` | TypeScript source of the page (`src/main.ts`, native network backend, paste, links, touch selection, terminal sizing) and its unit tests |
| `Tests/UnkernelTests/` | Unit tests for the `Core` logic |
| `Tests/UnkernelUITests/` | UI tests: rotation with the keyboard bar, clipboard, App Store screenshots |
| `Scripts/` | Web bundle build, distro fetch, package manifests, App Store screenshots, and the CI signing and TestFlight scripts |
| `.github/workflows/` | `testflight.yml` (test, publish), plus two manual read-only ASC diagnostics |
| `project.yml` | XcodeGen spec (`Unkernel.xcodeproj` is generated and gitignored) |
| `LICENSE`, `NOTICE`, `SOURCE-OFFER.md` | The app's license, what is bundled under which license, and the GPL-2.0 §3(b) written source offer |
| `docs/` | Documentation (index below) |

## Architecture in brief

SwiftUI hosts a `WKWebView` (`TerminalWebView`) that loads
`unkernel://app/index.html` through a `WKURLSchemeHandler` (`AppSchemeHandler`
with `WebAssetResponder`: exact MIME types, `Range`, COOP/COEP/CORP headers).
The page (`web/src/main.ts`) creates the unkernel kernel with one CPU, the
chosen distro image, a persistent data disk and a native network backend, and
renders it in xterm.js. Swift and the page talk through
`webkit.messageHandlers.uk` (page to native) and `callAsyncJavaScript` (native to
page). Guest TCP connections cross that bridge to `NWConnection` sockets.
`VMController` (`@Observable`) tracks the boot phase, settings and diagnostics.
Full details and the reasoning behind custom scheme versus a loopback server are in
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Requirements

**To run:** an iPhone or iPad on iOS / iPadOS 27 or later (JSPI).

**To build and test locally:**

- macOS with Xcode (CI uses Xcode 26.6 today; Xcode 27 is needed for the iOS 27
  deployment target and to run a real boot in the simulator, because older
  simulator runtimes have no JSPI).
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
- `curl` and `shasum` (to fetch `debian.erofs`).
- Only if you rebuild the web bundle: Node 20+ and, for package manifests,
  `autoconf automake libtool pkgconf zstd`.

## Building locally

```sh
brew install xcodegen          # once
Scripts/fetch-distros.sh       # once per checkout: debian.erofs (78 MB, SHA-256 verified)
xcodegen generate
open Unkernel.xcodeproj        # or:
xcodebuild -project Unkernel.xcodeproj -scheme Unkernel \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build CODE_SIGNING_ALLOWED=NO
```

`App/Web/` is committed except `debian.erofs`, so the Xcode build needs no Node.
Without `debian.erofs` the app still builds and boots Alpine, and says so in
Settings › Distribution. Local, simulator and test builds have no Sentry DSN, so
they send nothing. To rebuild the web bundle, bump unkernel, regenerate package
manifests or capture App Store screenshots, see [docs/RELEASING.md](docs/RELEASING.md).

On a simulator older than iOS 27 the app shows the unsupported screen. DEBUG builds
accept `-UKForceTerminal YES` to show the terminal without JSPI (keys echo
locally, no kernel). Other DEBUG-only launch arguments are listed in
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and [docs/MEMORY.md](docs/MEMORY.md).

## Testing

```sh
xcodebuild test -project Unkernel.xcodeproj -scheme Unkernel \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' CODE_SIGNING_ALLOWED=NO
python3 -m unittest discover -s Scripts -p 'test_*.py'    # CI signing scripts
(cd web && npm ci && npm test)                            # web unit tests
```

- **Unit tests** (`Tests/UnkernelTests`): asset server and ranges, MIME types,
  link policy, app links, memory policy (including the recovery step-down ladder), settings and keys,
  terminal geometry, telemetry policy and privacy manifest, feedback context,
  distros and network helpers, and package manifests (which fail if a manifest no longer
  matches the bundled image).
- **UI tests** (`Tests/UnkernelUITests`): `RotationTests` (every orientation three
  times with the keyboard bar in use, the regression test for the build 8 crash),
  `ClipboardTests`, and `AppStoreScreenshots` (skips itself unless `UK_SHOT_DIR`
  is set, so normal runs are unchanged). The UI tests use the DEBUG terminal-only mode.
- **CI** runs the Xcode tests, the Python tests and
  `shasum -c App/Web/SHA256SUMS`. The `web/` tests are not run in CI.
- **Not covered by automation:** a real boot of Debian or Alpine (needs JSPI,
  which the iOS 26.x simulator lacks), real-device memory limits, and network
  throughput on a device. Those need a device or an iOS 27 simulator.

## CI and TestFlight

`.github/workflows/testflight.yml` runs on the org's self-hosted Mac mini runner
(labels `self-hosted, macOS, ARM64, mac-mini`):

- **`test`**, on pull requests, pushes to `main` and manual runs: fetch the
  distro images, generate the project, verify the web bundle checksums, run the
  signing-script tests, then build and test on a per-run simulator from a copy
  of the checkout on the internal disk. One run per branch, and simulator jobs
  are serialised.
- **`publish`**, on every push to `main` (or a manual run with `publish=true`):
  manual Apple Distribution signing from an isolated keychain, archive in
  Release with the build number set to the commit count, export and upload to
  TestFlight, then add the build to every internal group.

CI never submits to App Review. Full workflow notes are in
[docs/RELEASING.md](docs/RELEASING.md).

### Secrets (names only, never commit values)

| Secret | Purpose |
| --- | --- |
| `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` | App Store Connect API key (the `.p8` as raw PEM text) |
| `APPLE_DISTRIBUTION_CERT_P12`, `APPLE_DISTRIBUTION_CERT_PASSWORD` | Apple Distribution certificate for signing |
| `SENTRY_DSN` | Sentry project `jarobe/unkernel-ios`; injected at archive time only. Without it, crash reports and shake-to-report are off |
| `POSTHOG_API_KEY`, `POSTHOG_HOST` | Reserved for planned PostHog events; nothing reads them yet |

## Telemetry and privacy

Sentry is configured to match the App Store Connect App Privacy label: only
Crash Data, Other Diagnostic Data and Other User Content (a bug report the user
chooses to send), none linked to the user and none used for tracking. Nothing
from the terminal is collected automatically. PostHog is planned but not
implemented. See [docs/TELEMETRY.md](docs/TELEMETRY.md). The Sentry project should
have **Prevent storing of IP addresses** enabled.

## Troubleshooting

**The app says "Requires iOS 27 or later".** The device or simulator has no JSPI.
Use iOS / iPadOS 27 or later. For UI work on an older simulator use a DEBUG build
with `-UKForceTerminal YES`.

**"Out of memory" card, or the machine restarts on its own.** iOS killed the
web content process (jetsam). During boot the app boots again one size lower
(at most three boots per launch, JIT off at the iPad floor), and while running it
restarts once and restores the recent terminal text. A second kill within two
minutes lowers memory and shows the card (Start Again / Open Settings). Pick a
smaller size in Settings › Memory and check Settings › Diagnostics (requested and
allocated RAM, memory warnings, stops, boot kills). **Known open problem:** on an
M2 iPad the VM is still killed at 256 MiB (JAR-342), so some of those kills may
not be guest memory at all. Please report the Diagnostics screen or shake to send
a bug report. See [docs/MEMORY.md](docs/MEMORY.md).

**Settings says Debian is missing / the app boots Alpine.** `debian.erofs` is not
in git. Run `Scripts/fetch-distros.sh`, then `xcodegen generate` again.

**Crash reports or shake-to-report do nothing.** The build has no Sentry DSN. Local
builds never have one. For TestFlight builds, check that the `SENTRY_DSN` secret is
set (the publish job logs a warning when it is not).

**CI: simulator tests hang or "timed out while preparing to run tests".** Since the
Mac mini rebooted, simulator processes block forever opening any file on the external
drive `/Volumes/Projects`, where the runner's work folders live (host processes are
fine). The workflow therefore copies the checkout to
`~/Library/Caches/unkernel-ci/` on the internal disk and runs `xcodebuild` from
there with `-collect-test-diagnostics never` (otherwise it spends 10 minutes
collecting diagnostics after the tests have passed). Restoring simulator access to
`/Volumes/Projects` is an open infrastructure item. If a run still fails to start,
the workflow erases the simulator and retries once; a real test failure is never
retried.

**CI: a TestFlight upload failed on signing.** The bundle ID and App Store profile
are created automatically through the ASC API, but the App Store Connect app record
for `dev.jarobe.unkernel` must already exist. Signing needs the org-level
distribution certificate secrets. The read-only `ASC inspect` and `ASC crashes`
workflows help diagnose testers and crash logs.

**App Store screenshots script exits immediately.** It needs Xcode 27 and an iOS 27
simulator runtime; with anything older it exits before creating a simulator.

**Disk full on the runner.** The workflow's first step removes its own old
simulators and caches. Cancelled jobs cannot clean up after themselves.

## Licensing

The app's own code (`App/Sources`, `Tests`, `web/src`, `Scripts`) is
**GPL-2.0-or-later** ([`LICENSE`](LICENSE)). It bundles the unkernel kernel
(GPL-2.0), the unkernel SDK and xterm.js (MIT), and a Debian 13 and an Alpine 3.24
image whose packages carry their own licenses. [`NOTICE`](NOTICE) summarises this,
[`SOURCE-OFFER.md`](SOURCE-OFFER.md) is the written source offer, and everything is
shown in the app under Settings › Acknowledgements. Debian is a registered
trademark of Software in the Public Interest, Inc. Unkernel is not affiliated with
or endorsed by the unkernel, Debian or Alpine projects. See
[docs/LICENSING.md](docs/LICENSING.md), including the App Store additional
permission, and [docs/pre-public-checklist.md](docs/pre-public-checklist.md) for what
must be settled before the repository goes public.

## Documentation index

| Document | Contents |
| --- | --- |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Components, bridge, scheme handler, network, UI, distros, rotation crash |
| [docs/MEMORY.md](docs/MEMORY.md) | Measurements, tiers, recovery policy, known iPad problem |
| [docs/RELEASING.md](docs/RELEASING.md) | Versions, CI, TestFlight, rebuilding the web bundle, screenshots |
| [docs/TELEMETRY.md](docs/TELEMETRY.md) | Sentry, shake to report, privacy label, planned PostHog |
| [docs/LICENSING.md](docs/LICENSING.md) | Licenses, bundled components, App Store permission |
| [docs/APP_STORE.md](docs/APP_STORE.md) | Readiness, decisions, open items, review risks |
| [docs/CONTRIBUTING.md](docs/CONTRIBUTING.md) | Workflow, Linear, Faqtory, ground rules |
| [docs/pre-public-checklist.md](docs/pre-public-checklist.md) | Items before the repository goes public |

## Links

- App site and policy pages (planned): `https://unkernel.jarobe.dev`, `/privacy`, `/support`
- Upstream project: <https://unkernel.dev>, <https://github.com/pithings/unkernel>
- Linear: team `JAR`, issues JAR-317 to JAR-342 (Unkernel iOS)
- Open PRs at the time of writing: [#3](https://github.com/jarobelabs/unkernel-ios/pull/3) iOS 27, [#11](https://github.com/jarobelabs/unkernel-ios/pull/11) privacy manifest, [#13](https://github.com/jarobelabs/unkernel-ios/pull/13) multiple machines

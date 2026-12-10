# Unkernel for iPhone and iPad

A native iOS / iPadOS app that boots a real Linux kernel, compiled to
WebAssembly, to a Debian (default) or Alpine shell, with real network access
through the device's own sockets, or fully offline if you switch the network
off. It is
[unkernel.dev](https://unkernel.dev) in a native shell: the
[`unkernel`](https://github.com/pithings/unkernel) SDK and kernel run in a
`WKWebView` and an [xterm.js](https://xtermjs.org) terminal. SwiftUI provides
the native parts: the keyboard bar, settings, licenses and the screen shown on
unsupported iOS versions.

> **Requires iOS / iPadOS 27.** unkernel needs WebAssembly JSPI
> (`WebAssembly.Suspending` / `WebAssembly.promising`), which WebKit ships
> starting with Safari 27. Older versions show a "Requires iOS 27 or later"
> screen listing what `checkSupport()` found missing. The deployment target is
> still iOS 17, so the app installs anywhere and explains itself instead of
> being hidden from older devices.

## Layout

| Path | What |
| --- | --- |
| `App/Sources/` | Swift: `UnkernelApp`, `Views/` (SwiftUI), `Web/` (web view, scheme handler, VM controller), `Core/` (pure logic, unit-tested) |
| `App/Web/` | **Built, committed** web bundle served to the web view: `index.html`, `app.js`, `app.css`, `unkernel.wasm` (kernel), `alpine.erofs` (4 MB), `build-info.json`, `SHA256SUMS`; plus **`debian.erofs` (78 MB, gitignored, fetched by `Scripts/fetch-distros.sh`)** |
| `App/Resources/Licenses/` | License texts shown in Acknowledgements (written by the build script) |
| `App/Resources/Assets.xcassets` | App icon (made by `Scripts/make-icon.swift`), accent and launch colors |
| `web/` | Web source: `package.json` + `package-lock.json` (pinned), `src/main.ts` (terminal + boot), `src/nativenet.ts` (network backend), `src/termsize.ts`, `src/index.html`, `src/style.css` |
| `Scripts/build-web.sh` | Reproducible web build into `App/Web/` |
| `Scripts/fetch-distros.sh` | Downloads and SHA-256-verifies `debian.erofs` into `App/Web/` (idempotent) |
| `Tests/UnkernelTests/` | XCTest: Range parsing, MIME types, path safety, headers, settings, keys, terminal geometry, distros, DNS |
| `Tests/UnkernelUITests/` | XCUITest: rotation through every orientation with the keyboard bar in use (crash regression) |
| `project.yml` | XcodeGen spec (`Unkernel.xcodeproj` is generated and gitignored) |
| `.github/workflows/testflight.yml` | CI: tests on every push/PR; TestFlight on push to `main` |

## Building

```sh
brew install xcodegen          # once
Scripts/fetch-distros.sh       # once per checkout: debian.erofs (78 MB, verified)
xcodegen generate
open Unkernel.xcodeproj        # or:
xcodebuild -project Unkernel.xcodeproj -scheme Unkernel \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build CODE_SIGNING_ALLOWED=NO
xcodebuild test -project Unkernel.xcodeproj -scheme Unkernel \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' CODE_SIGNING_ALLOWED=NO
```

The Xcode build needs no Node: `App/Web/` is committed except `debian.erofs`,
which `Scripts/fetch-distros.sh` downloads from the pinned unkernel release
(public GitHub asset, checked against its SHA-256). Without it the app still
builds and boots Alpine, and says so in Settings › Distribution. The app is
about 100 MB with both images.

### Rebuilding the web bundle

```sh
Scripts/build-web.sh     # Node 20+ and curl; then commit App/Web and App/Resources/Licenses
```

The script runs `npm ci` in `web/`, downloads `alpine.erofs`, `distros.json` and
`THIRD-PARTY.md` from the matching unkernel GitHub release, and checks every
download against a SHA-256 pinned in the script. It also checks the kernel wasm
from npm against a pinned SHA-256. It then bundles `src/main.ts` with esbuild
(ESM, so the SDK's `new URL("./unkernel.wasm", import.meta.url)` still resolves
next to `app.js`), copies the kernel and image, writes `build-info.json` and
`SHA256SUMS`, and refreshes the license texts. CI runs
`shasum -c App/Web/SHA256SUMS` to catch a half-committed build.

To bump unkernel: change the version in `web/package.json`, run
`npm install --package-lock-only` in `web/`, then update `UNKERNEL_VERSION`,
`UNKERNEL_COMMIT` and the SHA-256 values in `Scripts/build-web.sh`.

Pinned versions (`App/Web/build-info.json`):

| Component | Version | SHA-256 |
| --- | --- | --- |
| unkernel (npm, SDK + kernel) | `0.3.0-261208-e33fa0c` (commit `e33fa0cd7c874eda0f3d586eb58832b14ccea7b1`) | `unkernel.wasm` `d22b3b9d…f1085e` |
| Debian image (default) | `debian-13.7-f690ed220a14dcec` (release `v0.3.0-261208-e33fa0c`), 77,791,232 bytes | `debian.erofs` `15c80aff…7cdf78` |
| Alpine image | `alpine-3.24.4-aec4c39d8fbadfdc` (release `v0.3.0-261208-e33fa0c`), 4,046,848 bytes | `alpine.erofs` `dc82c43f…f297046a` |
| @xterm/xterm, @xterm/addon-fit | 6.0.0, 0.11.0 | npm integrity in `web/package-lock.json` |

### App Review notes (guideline 2.5.2)

The app's own code, the kernel and both distro images are in the bundle;
nothing the app or its web view runs natively or as page script is downloaded.
With the network on, the guest Linux can download packages from Debian's or
Alpine's mirrors (`apt`, `apk`, including the images' built-in
"command not found → install" helper). Those packages are aarch64 Linux
binaries that execute only inside the WebAssembly virtual machine, interpreted
by the kernel's emulator. They never run as native iOS code and cannot call
iOS APIs. The Network toggle in Settings keeps the machine fully offline.

## Architecture

```
SwiftUI (ContentView, Settings, Acknowledgements, UnsupportedView, BootOverlay)
   │  @Observable VMController  ── phase, ctrl state, diagnostics, log
   ▼
TerminalHostView ── TerminalWebView (WKWebView, ⌘ shortcuts)
   │                 KeyboardAccessoryBar (our view, pinned to keyboardLayoutGuide)
   │  unkernel://app/index.html
   │                                   NativeNetwork (NWConnection per guest TCP
   │                                   connection, getaddrinfo) ⇄ web/src/nativenet.ts
   ▼
AppSchemeHandler (WKURLSchemeHandler) → WebAssetResponder (MIME, Range, COOP/COEP/CORP)
   │
   ▼
web/src/main.ts: xterm.js  ⇄  unkernel createKernel({ kernel, distro: <debian|alpine>.erofs,
                                                    disks: [data], net: nativeBackend })
```

Bridge:
- **Page to native:** `webkit.messageHandlers.uk.postMessage({type, …})` sends
  `loaded`, `environment`, `support`, `stage` (boot progress), `running`,
  `exited`, `error`, `ctrl`, `log`, `diskError` and `net` (socket operations).
- **Native to page:** `callAsyncJavaScript` with typed arguments calls
  `window.UK.input/key/setCtrl/paste/selection/screenText/setFontSize/refit/focus/blur/sync/stats/netStats`,
  and `window.UKNet.event/resolved` for sockets (called synchronously so a
  connection's chunks stay in order). Settings reach the page at load through a
  `window.UK_CONFIG` user script: `{fontSize, persist, distro, network, forceTerminal}`.

Machine: one CPU, running inline on the page's thread (`cpus: 1`, no
`worker`). The SDK picks the memory size (`autoMemoryMiB()`: 512 MiB on a
phone, with its fallback sizes), as unkernel.dev does.

### Distributions

Debian 13 is the default, as on unkernel.dev; Alpine 3.24 is the alternative
(Settings › Distribution, applied at the next restart). Both images are
bundled and served by the scheme handler with Range support. The SDK reads them
lazily: `Data(contentsOf:options: .alwaysMapped)` maps the 78 MB file, and only
the ranges the guest touches are paged in. A Range probe against
`debian.erofs` returns `206 bytes 1024-1031/77791232` in the simulator. Each
distro keeps its own changes on the persistent disk under
`/data/distros/<name>/`. If `debian.erofs` is missing from a dev build, the app
boots Alpine and shows why.

### Network

unkernel.dev gives the guest a network through a Wisp WebSocket proxy
(`wss://wisp.unkernel.dev:6680/wisp`) and a CORS apt mirror. Both enforce an
Origin allowlist (`https://unkernel.dev` gets in; `unkernel://app` and
`127.0.0.1` get 404 / "Origin not allowed"), and the app does not impersonate
the site. Instead it implements the SDK's pluggable `NetBackend`
(`createKernel({ net })`) natively:

- `web/src/nativenet.ts` turns `connect/write/end/destroy/pause/resume` and
  `lookup` into `{type:"net", op}` messages. Writes are base64, at most 48 KiB
  per message, and `buffered` is tracked until native acks each one (`sent`
  then `onDrain`).
- `App/Sources/Web/NativeNetwork.swift` runs one `NWConnection` per guest TCP
  connection: IPv4, no Nagle, a 20 s connect timeout, at most 256 connections
  and 1 MiB unacked per connection. It reads in 64 KiB chunks and stops
  reading while the guest's window is full. A guest FIN is sent with a final
  `isComplete` send, so half-close is real. DNS goes through `getaddrinfo`
  (AF_INET) off the main thread, and NXDOMAIN becomes `ENOTFOUND`.
  Restart, reload or a web-process crash drop every socket.
- The guest therefore gets real addresses, half-close, ssh / https / apt / git
  to anything the device can reach, and no third-party relay. There is no UDP
  beyond what the SDK's stack answers itself (DHCP, DNS), no ICMP and no
  inbound connections.
- `NSLocalNetworkUsageDescription` explains the iOS prompt that appears when a
  guest program reaches a LAN host. No ATS exception is needed: the sockets are
  Network.framework, not URL loads. The page itself still loads only bundled
  assets.
- The images' command-not-found helpers (Debian `kw-apt-install`, Alpine
  `apk add cmd:NAME`) install missing programs on first use. For example,
  `ssh user@host` installs `openssh-client` and then connects.
- Settings › Network: on by default, applied at the next restart, with live
  counters (connections, bytes, lookups). When the app is in the background,
  iOS may kill the sockets; the guest then sees resets.
- Verified in the simulator: a DEBUG self-test in forced-terminal mode (see
  below) resolved `example.com`, ran `HEAD / HTTP/1.1` over a native socket,
  got `HTTP/1.1 200 OK`, half-closed and closed cleanly, and mapped
  `does-not-exist.invalid` to `ENOTFOUND`. Throughput on a real device is not
  measured yet.

Persistence: the SDK's data disk (`{ kind: "data", template: "bundled" }`) is
stored in the page origin's IndexedDB in the default (persistent)
`WKWebsiteDataStore`. The root file system's changes and `/data` survive
restarts. If the disk cannot be opened, the SDK falls back to memory and logs
why (Settings › Diagnostics › Log). Settings can turn persistence off (applies
at the next restart) or erase the disk.

Lifecycle: Restart flushes the disk (`vm.sync()`) and then reloads the page,
which frees the old kernel's memory. A guest `reboot` reloads automatically,
at most 3 times a minute. `poweroff` shows a "Start Again" card. If iOS kills
the web content process (memory pressure), the app shows an error card. Going
to the background flushes the disk.

### Serving the web build: custom scheme, not a loopback server

Assets are served by a `WKURLSchemeHandler` on `unkernel://app/`, with:
- exact MIME types (`application/wasm` for streaming compilation, `text/javascript`);
- single-range `Range` support (`206` / `Content-Range` / `Accept-Ranges`, `416`
  when unsatisfiable), which the SDK uses to read `alpine.erofs` lazily;
- `Cross-Origin-Opener-Policy: same-origin`, `Cross-Origin-Embedder-Policy: require-corp`,
  `Cross-Origin-Resource-Policy: same-origin` on every response;
- memory-mapped files, with large bodies streamed in 1 MiB chunks that stop
  when WebKit cancels the task.

I measured this in WKWebView on the iOS 26.5 simulator. The page reports its
environment at every launch, and the log includes `typeof WebAssembly.Suspending`.

| | `unkernel://app/` (scheme handler) | `http://127.0.0.1:PORT/` (loopback, same headers) |
| --- | --- | --- |
| `isSecureContext` | **true** | true |
| `crossOriginIsolated` / `SharedArrayBuffer` | false / undefined | **true / function** |
| Web Worker from `blob:` | ok | ok |
| IndexedDB | ok | ok |
| `fetch` with `Range` | 206 + Content-Range | 206 + Content-Range |
| `WebAssembly.compileStreaming` | function | function |
| `WebAssembly.Suspending` (JSPI) | undefined (iOS 26.5) | undefined (iOS 26.5) |
| Origin stable across launches | **yes** | only with a fixed port |

The scheme handler gives a secure context, workers, IndexedDB and Range. It does
not give cross-origin isolation: WebKit ignores COOP/COEP on custom schemes. Isolation
only matters for SharedArrayBuffer, which unkernel needs for SMP (several CPUs)
and for worker mode's shared-memory transport. v1 boots one CPU inline, which
needs neither. Worker mode is also marked experimental upstream. Weighed against
that, a loopback server would add an extra moving part: a listener to restart
after the app is suspended, a port other apps on the device can reach, and an
origin that changes with the port. A changing origin would orphan the
IndexedDB data disk. So v1 uses the scheme handler.

If SMP becomes worthwhile, the answer is a fixed-port `NWListener` on
127.0.0.1 that reuses `WebAssetResponder`; the responder is
transport-independent for that reason. DEBUG builds accept
`-UKStartURL http://127.0.0.1:PORT/index.html` to rerun the comparison.

### Native UI

- A full-screen terminal inside the safe area, dark theme, in every
  orientation. iPhone supports portrait and both landscapes; iPad supports all
  four, plus Split View and Stage Manager (no `UIRequiresFullScreen`). The left
  and right safe areas keep the terminal clear of the Dynamic Island in
  landscape. After a size change settles, the host view asks the page to refit
  once (debounced 150 ms natively and 60 ms + rAF in the page). Zero, NaN or
  sub-cell sizes are never sent to the guest (`TerminalGeometry`,
  `termsize.ts`), and the guest gets `SIGWINCH` only on a real change.
- A keyboard accessory bar: esc, tab, **ctrl** (sticky: it applies to the next
  key typed or tapped and lights up while armed), ← ↑ ↓ → (hold to repeat;
  application-cursor aware, so vi/less work), `|` `~` `/` `-`, paste, and hide
  keyboard. It is a plain view in our own window, pinned to
  `keyboardLayoutGuide`, and shown only above a software keyboard (hidden with
  a hardware keyboard). It has no gesture recognizers: key repeat uses
  `touchDown` / `touchUp*` / `touchCancel` with a timer that stops on rotation,
  hide, window change and deinit. **WebKit's own form bar (‹ › ✓) still shows
  between our bar and the keyboard on iPhone.** No public API hides it, and the
  private class swap that used to hide it was removed (see below).
- Hardware keyboards: xterm handles keys, including Ctrl and Cmd-V paste.
  App shortcuts: ⌘+ / ⌘− / ⌘0 change the text size, ⌘. sends Esc.
- Toolbar: smaller and larger text (saved in UserDefaults), and a menu with
  Paste, Copy (the selection, or the screen if nothing is selected), Copy
  Screen, Show Keyboard and Restart Machine.
- Settings: text size, distro picker and the running image, network toggle and
  live counters, machine info (kernel version, CPUs, memory), Keep Changes
  toggle, Erase Saved Data, diagnostics (JSPI,
  secure context, isolation, workers, IndexedDB, Range, storage, boot time,
  log), and links.
- Acknowledgements: the GPL-2.0 notice for the Linux kernel and unkernel kernel,
  with the exact source (commit and release links) and the full GPL text; MIT
  texts for the unkernel SDK, xterm.js and its fit addon; and the release's
  `THIRD-PARTY.md` (BusyBox, Debian, Alpine and others); Debian and Alpine
  notices (per-package licenses in `/usr/share/doc/*/copyright`, the Debian
  trademark note).

### Rotation crash (TestFlight build 8) and the DEBUG bypass

Build 8 aborted on an iPhone 17 Pro running iOS 27.3 after the device was
turned sideways: `-[__NSArrayM insertObject:atIndex:]: object cannot be nil` in
`-[UIGestureRecognizer _delayTouch:forEvent:]`, inside `UIWindow sendEvent:`,
with no app frames. A gesture recognizer that delays touches tried to store a
touch that UIKit could no longer resolve: its view had moved between windows
mid-event. At the time, our only views and recognizers outside the app's own
window were the keyboard accessory bar, which WebKit's content view returned
through a runtime class swap (`object_setClass` on `WKContentView`), and its
`UILongPressGestureRecognizer`s (`delaysTouchesEnded` defaults to YES). That
bar lived in the keyboard's window, which iOS tears down and re-hosts on
rotation.

The old code did not crash on the iOS 26.5 simulator: four rounds of rotations
with keys held and tapped completed cleanly, so the root cause is inferred, not
reproduced. The fix removes every suspect:
- no class swap and no private WebKit names;
- the bar lives in our window, not the keyboard's;
- no gesture recognizers in the bar;
- repeat timers are cancelled on rotation;
- debounced, guarded refits.

`UnkernelUITests` rotates through every orientation (plus upside down on iPad)
three times with the bar in use, and runs in CI (about 50 s).

DEBUG builds only (`#if DEBUG`, absent from Release):
- `-UKForceTerminal YES` shows the terminal without JSPI (keys echo locally)
  and, with the network on, runs the native-socket self-test.
- `-UKShowKeyboardBar YES` keeps the bar visible without a software keyboard.
- `-UKStartURL` loads the page from another origin.

## Licensing

`App/Web/unkernel.wasm` is Linux plus unkernel's
kernel code, under GPL-2.0. Its complete corresponding source is
<https://github.com/pithings/unkernel/tree/e33fa0cd7c874eda0f3d586eb58832b14ccea7b1>
(release <https://github.com/pithings/unkernel/releases/tag/v0.3.0-261208-e33fa0c>).
The unkernel SDK is MIT. Debian and Alpine packages keep their own licenses
(Debian is a registered trademark of Software in the Public Interest, Inc.). All of these
are shown in the app under Settings › Acknowledgements.

## CI / TestFlight

`.github/workflows/testflight.yml` follows **textvault-ios**. Every job runs on
the org runner `[self-hosted, macOS, ARM64, mac-mini]`. The signing helpers
are in `Scripts/` (Python):

| Script | Role |
| --- | --- |
| `ci_signing.py` | Shared helpers and the target table: `dev.jarobe.unkernel` → target `Unkernel`, no entitlements, portal name "Unkernel"; `REPO = jarobelabs/unkernel-ios` |
| `verify_ci_signing_identity.py` | Fails early unless the imported p12 is Apple Distribution; exports its serial |
| `prepare_appstore_signing.py` | ASC API: **registers the bundle ID if missing**, enables needed capabilities (none), creates or reuses an `IOS_APP_STORE` profile for the CI cert, installs it, and writes the manual `exportOptions.plist` and signing map |
| `apply_ci_signing.py` | Patches only Unkernel's Release config in the generated pbxproj to Manual + Distribution + that profile (`project.yml` stays Automatic for local builds) |
| `distribute_testflight.py` | Waits for processing and adds the build to every internal TestFlight group |
| `test_ci_signing.py` | Unit tests (no certs, keychain or network): `python3 -m unittest discover -s Scripts -p 'test_*.py'` |

- **test** (every push and PR): reclaim disk (the runner's disk is nearly full),
  run `Scripts/fetch-distros.sh` (debian.erofs) and `xcodegen generate`, verify
  the `App/Web` checksums (which include debian.erofs), run the signing-script
  unit tests, create a per-run "Unkernel CI …" simulator, and run
  `xcodebuild test` (unit tests plus the rotation UI test), then delete the
  simulator and `.build`.
- **publish** (push to `main`, or manual with `publish=true`):
  0. Run `Scripts/fetch-distros.sh` before `xcodegen generate`, so the archive bundles Debian.
  1. Write `ASC_KEY_P8`, the raw .p8 PEM text (not base64).
  2. Import `APPLE_DISTRIBUTION_CERT_P12` / `APPLE_DISTRIBUTION_CERT_PASSWORD`
     into an isolated keychain, and verify it is Apple Distribution.
  3. Run `prepare_appstore_signing.py`, then `apply_ci_signing.py`.
  4. Archive (Release). The build number is `git rev-list --count HEAD`.
  5. Export with the generated manual exportOptions (`destination: upload`),
     which uploads to TestFlight.
  6. Run `distribute_testflight.py --bundle-id dev.jarobe.unkernel`.
  7. Clean up the key, keychain, venv and DerivedData.

Secrets used: `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8`,
`APPLE_DISTRIBUTION_CERT_P12`, `APPLE_DISTRIBUTION_CERT_PASSWORD`.

The app has no App Groups or other entitlements. The ASC API cannot create app
groups, so adding one would need a manual developer-portal step. The bundle ID
is registered automatically, but the App Store Connect *app record* for
`dev.jarobe.unkernel` (team `93ULHT2WRG`) must exist before the first upload.
The committed `exportOptions.plist` (the same as textvault's) is only for local
`-exportArchive`; CI uses the generated manual one.

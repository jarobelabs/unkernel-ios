# Unkernel for iPhone and iPad

A native iOS / iPadOS app that boots a real Linux kernel, compiled to
WebAssembly, to an Alpine Linux shell, fully offline. It is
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
| `App/Web/` | **Built, committed** web bundle served to the web view: `index.html`, `app.js`, `app.css`, `unkernel.wasm` (kernel), `alpine.erofs` (distro), `build-info.json`, `SHA256SUMS` |
| `App/Resources/Licenses/` | License texts shown in Acknowledgements (written by the build script) |
| `App/Resources/Assets.xcassets` | App icon (made by `Scripts/make-icon.swift`), accent and launch colors |
| `web/` | Web source: `package.json` + `package-lock.json` (pinned), `src/main.ts`, `src/index.html`, `src/style.css` |
| `Scripts/build-web.sh` | Reproducible web build into `App/Web/` |
| `Tests/UnkernelTests/` | XCTest: Range parsing, MIME types, path safety, headers, settings, keys |
| `project.yml` | XcodeGen spec (`Unkernel.xcodeproj` is generated and gitignored) |
| `.github/workflows/testflight.yml` | CI: tests on every push/PR; TestFlight on push to `main` |

## Building

```sh
brew install xcodegen          # once
xcodegen generate
open Unkernel.xcodeproj        # or:
xcodebuild -project Unkernel.xcodeproj -scheme Unkernel \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build CODE_SIGNING_ALLOWED=NO
xcodebuild test -project Unkernel.xcodeproj -scheme Unkernel \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' CODE_SIGNING_ALLOWED=NO
```

The Xcode build needs neither Node nor the network: `App/Web/` is committed.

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
| Alpine image | `alpine-3.24.4-aec4c39d8fbadfdc` (release `v0.3.0-261208-e33fa0c`) | `alpine.erofs` `dc82c43f…f297046a` |
| @xterm/xterm, @xterm/addon-fit | 6.0.0, 0.11.0 | npm integrity in `web/package-lock.json` |

No executable code is downloaded at runtime (App Review guideline 2.5.2).
Everything the web view runs is in the app bundle.

## Architecture

```
SwiftUI (ContentView, Settings, Acknowledgements, UnsupportedView, BootOverlay)
   │  @Observable VMController  ── phase, ctrl state, diagnostics, log
   ▼
TerminalWebView (WKWebView)  ── custom keyboard accessory bar, ⌘ shortcuts
   │  unkernel://app/index.html
   ▼
AppSchemeHandler (WKURLSchemeHandler) → WebAssetResponder (MIME, Range, COOP/COEP/CORP)
   │
   ▼
web/src/main.ts: xterm.js  ⇄  unkernel createKernel({ kernel, distro: alpine.erofs, disks: [data] })
```

Bridge:
- **Page to native:** `webkit.messageHandlers.uk.postMessage({type, …})` sends
  `loaded`, `environment`, `support`, `stage` (boot progress), `running`,
  `exited`, `error`, `ctrl`, `log` and `diskError`.
- **Native to page:** `callAsyncJavaScript` with typed arguments calls
  `window.UK.input/key/setCtrl/paste/selection/screenText/setFontSize/focus/blur/sync/stats`.
  Settings reach the page at load through a `window.UK_CONFIG` user script.

Machine: one CPU, running inline on the page's thread (`cpus: 1`, no
`worker`). The SDK picks the memory size (`autoMemoryMiB()`: 512 MiB on a
phone, with its fallback sizes). There is **no network**; Settings shows
"Network: Off (offline)". The guest's network needs a Wisp proxy in browsers
and is left for a later version.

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

- A full-screen terminal inside the safe area, dark theme. It sits above the
  keyboard via `keyboardLayoutGuide`, and xterm refits on resize, so the guest
  gets `SIGWINCH`.
- A keyboard accessory bar: esc, tab, **ctrl** (sticky: it applies to the next
  key typed or tapped and lights up while armed), ← ↑ ↓ → (hold to repeat;
  application-cursor aware, so vi/less work), `|` `~` `/` `-`, paste, and hide
  keyboard. WebKit's own form bar is replaced by swapping the web content
  view's class at runtime for a subclass that returns our bar from
  `inputAccessoryView`.
- Hardware keyboards: xterm handles keys, including Ctrl and Cmd-V paste.
  App shortcuts: ⌘+ / ⌘− / ⌘0 change the text size, ⌘. sends Esc.
- Toolbar: smaller and larger text (saved in UserDefaults), and a menu with
  Paste, Copy (the selection, or the screen if nothing is selected), Copy
  Screen, Show Keyboard and Restart Machine.
- Settings: text size, machine info (distro, kernel version, CPUs, memory,
  network off), Keep Changes toggle, Erase Saved Data, diagnostics (JSPI,
  secure context, isolation, workers, IndexedDB, Range, storage, boot time,
  log), and links.
- Acknowledgements: the GPL-2.0 notice for the Linux kernel and unkernel kernel,
  with the exact source (commit and release links) and the full GPL text; MIT
  texts for the unkernel SDK, xterm.js and its fit addon; and the release's
  `THIRD-PARTY.md` (BusyBox, Alpine and others).

## Licensing

`App/Web/unkernel.wasm` is Linux plus unkernel's
kernel code, under GPL-2.0. Its complete corresponding source is
<https://github.com/pithings/unkernel/tree/e33fa0cd7c874eda0f3d586eb58832b14ccea7b1>
(release <https://github.com/pithings/unkernel/releases/tag/v0.3.0-261208-e33fa0c>).
The unkernel SDK is MIT. Alpine packages keep their own licenses. All of these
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
  `xcodegen generate`, verify the `App/Web` checksums, run the signing-script
  unit tests, create a per-run "Unkernel CI …" simulator, run `xcodebuild test`,
  then delete the simulator and `.build`.
- **publish** (push to `main`, or manual with `publish=true`):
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

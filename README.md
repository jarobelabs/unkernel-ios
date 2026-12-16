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
| `App/Sources/` | Swift: `UnkernelApp`, `Views/` (SwiftUI), `Web/` (web view, scheme handler, VM controller), `Telemetry/` (Sentry, shake to report), `Core/` (pure logic, unit-tested) |
| `App/PrivacyInfo.xcprivacy` | Privacy manifest matching the App Store Connect App Privacy label |
| `App/Web/` | **Built, committed** web bundle served to the web view: `index.html`, `app.js`, `app.css`, `unkernel.wasm` (kernel), `alpine.erofs` (4 MB), `build-info.json`, `SHA256SUMS`; plus **`debian.erofs` (78 MB, gitignored, fetched by `Scripts/fetch-distros.sh`)** |
| `App/Resources/Licenses/` | License texts shown in Acknowledgements (written by the build script), the bundled copies of `LICENSE` and `SOURCE-OFFER.md`, and the package manifests `debian-13-packages.tsv` / `alpine-3.24-packages.tsv` (written by `Scripts/gen-manifests.sh`) |
| `LICENSE`, `NOTICE`, `SOURCE-OFFER.md` | The app's license (GPL-2.0-or-later), what's bundled under which license, and the GPL-2.0 §3(b) written offer (see Licensing) |
| `docs/pre-public-checklist.md` | What must be settled before the repository goes public |
| `App/Resources/Assets.xcassets` | App icon (made by `Scripts/make-icon.swift`), accent and launch colors |
| `web/` | Web source: `package.json` + `package-lock.json` (pinned), `src/main.ts` (terminal + boot), `src/nativenet.ts` (network backend), `src/termsize.ts`, `src/index.html`, `src/style.css` |
| `Scripts/build-web.sh` | Reproducible web build into `App/Web/` |
| `Scripts/fetch-distros.sh` | Downloads and SHA-256-verifies `debian.erofs` into `App/Web/` (idempotent) |
| `Scripts/gen-manifests.sh` | Reads each image offline (`fsck.erofs`) and writes its package manifest TSV |
| `Scripts/build-erofs-utils.sh` | Builds a zstd-capable `fsck.erofs` into `web/.cache/` for `gen-manifests.sh` |
| `Tests/UnkernelTests/` | XCTest: Range parsing, MIME types, path safety, headers, settings, keys, terminal geometry, distros, DNS, bug report context, package manifests and license files |
| `Tests/UnkernelUITests/` | XCUITest: rotation through every orientation with the keyboard bar in use (crash regression); bar paste and selection mode (`ClipboardTests`); `AppStoreScreenshots` (skipped unless run by the screenshot script) |
| `web/test/` | `npm test` in `web/`: paste sanitizing and touch-selection helpers (`node --test`) |
| `Scripts/appstore-screenshots.sh` | App Store screenshots, iPhone 6.9" and iPad 13", into `appstore-screenshots/` (gitignored) |
| `project.yml` | XcodeGen spec (`Unkernel.xcodeproj` is generated and gitignored) |
| `.github/workflows/testflight.yml` | CI: tests on PRs and pushes to `main`; TestFlight on push to `main` |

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

### USB devices (DriverKit)

USB serial requires an **M-series iPad** and an opt-in device build. After
installing a signed build, open **Settings > Unkernel > Drivers**, enable
**UnkernelUSB**, return to Unkernel, and connect the device. The same toggle is
available under **Settings > General > Drivers**. The USB Serial row in
Unkernel Settings updates when the app returns to the foreground and when
ports attach or detach. With no active driver service and no recent evidence
that the driver ran, the row directs you to Settings because iPadOS does not
expose a public query for the toggle.
[Apple’s iPadOS DriverKit guide](https://developer.apple.com/documentation/driverkit/creating-drivers-for-ipados)

| USB serial device | VID:PID |
| --- | --- |
| Silicon Labs CP210x | `10C4:EA60` |
| WCH CH340 | `1A86:7523` |
| WCH CH9102 (CDC-ACM) | `1A86:55D4` |
| Espressif USB Serial/JTAG (CDC-ACM serial function) | `303A:1001` |
| FTDI FT232 and FT231X | `0403:6001`, `0403:6015` |
| USB CDC-ACM | Communications/control class `0x02`, ACM subclass `0x02`, paired with data class `0x0A` |

For Espressif `303A:1001`, CDC requests target interface 0 and serial data
uses the bulk endpoints on interface 1. The USB Serial/JTAG controller
handles line coding as a CDC request and uses DTR/RTS for reset and boot
signals. [USB descriptors](https://github.com/espressif/openocd-esp32/blob/master/doc/usb_adapters/esp_usb_jtag/303a_1001_esp_usb_jtag.txt) · [ESP32-S3 technical reference](https://documentation.espressif.com/esp32-s3_technical_reference_manual_en.pdf#page=1247)

```sh
UK_DRIVERKIT=1 xcodegen generate
xcodebuild -project Unkernel.xcodeproj -scheme UnkernelUSB \
  -sdk driverkit CODE_SIGNING_ALLOWED=NO build
```

Select the `Unkernel` scheme and an iPad destination in Xcode to build the
app with `UnkernelUSB.dext` under `Unkernel.app/SystemExtensions/`. Run
`xcodegen generate` without the opt-in for the standard simulator and
TestFlight configuration, which has no driver target or DriverKit entitlements.

App communication and dext USB transport provisioning are pending **JAR-338**.
Signed iPad validation must confirm activation, matching and metadata for each
adapter, CDC devices with multiple serial functions, loopback and modem
settings, and unplugging during reads and writes. The provisioning profiles
must authorize the matched USB IDs and interfaces, including class matching
for generic CDC-ACM.

The native `USBSerialManager` exposes ports, attach and detach events, and
exclusive serial connections. A connection opens at 9600 baud, 8N1, with
DTR and RTS deasserted. Each read or write accepts up to 4096 bytes and a
timeout of 1–500 ms. Reads may return empty data on timeout and writes may
report a partial byte count. The `Unkernel` simulator scheme includes the
Swift manager tests. Run the shared C++ protocol tests on the host with:

```sh
xcrun clang++ -std=c++17 -Wall -Wextra -Werror -I Driver \
  Driver/USBSerialProtocol.cpp Tests/USBSerialProtocolTests/main.cpp \
  -o /tmp/unkernel-usb-tests
/tmp/unkernel-usb-tests
```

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
`SHA256SUMS`, and refreshes the license texts (including the bundled copies of
`LICENSE` and `SOURCE-OFFER.md`). CI runs `shasum -c App/Web/SHA256SUMS` to
catch a half-committed build.

Last, if an `fsck.erofs` with zstd support is available, it runs `Scripts/gen-manifests.sh`, which
can also be run on its own:

```sh
brew install autoconf automake libtool pkgconf zstd   # once
Scripts/build-erofs-utils.sh       # once: fsck.erofs with zstd, into web/.cache/
Scripts/fetch-distros.sh           # debian.erofs must be present
bash Scripts/gen-manifests.sh      # then commit App/Resources/Licenses/*-packages.tsv
```

The images are zstd-compressed and Homebrew's `erofs-utils` is built without
zstd, hence the pinned source build. The script reads each image without booting
it (`fsck.erofs --extract` into a temporary directory). Debian rows come from
`var/lib/dpkg/status` plus each package's DEP-5 `usr/share/doc/<pkg>/copyright`,
with snapshot.debian.org and sources.debian.org links for the exact source
version. Alpine rows come from `lib/apk/db/installed` (name, version, license,
aports origin and commit). Each TSV's header records the image's SHA-256, and
`PackageManifestTests` fails if that no longer matches `build-info.json`, so a
manifest can't go stale when an image is bumped. A Debian package without a
copyright file in the image makes the script exit 3: GPL-2.0 §1 needs the
license to ship with the binaries, so that is an upstream image problem to
fix, not to hide.

To bump unkernel: change the version in `web/package.json`, run
`npm install --package-lock-only` in `web/`, then update `UNKERNEL_VERSION`,
`UNKERNEL_COMMIT` and the SHA-256 values in `Scripts/build-web.sh`.

Pinned versions (`App/Web/build-info.json`):

| Component | Version | SHA-256 |
| --- | --- | --- |
| unkernel (npm, SDK + kernel) | `0.3.0-261208-e33fa0c` (commit `e33fa0cd7c874eda0f3d586eb58832b14ccea7b1`) | `unkernel.wasm` `d22b3b9d…f1085e` |
| Debian image (default) | `debian-13.7-f690ed220a14dcec` (release `v0.3.0-261208-e33fa0c`), 77,791,232 bytes | `debian.erofs` `15c80aff…7cdf78` |
| Alpine image | `alpine-3.24.4-aec4c39d8fbadfdc` (release `v0.3.0-261208-e33fa0c`), 4,046,848 bytes | `alpine.erofs` `dc82c43f…f297046a` |
| @xterm/xterm, @xterm/addon-fit, @xterm/addon-serialize, @xterm/addon-web-links | 6.0.0, 0.11.0, 0.14.0, 0.12.0 | npm integrity in `web/package-lock.json` |

### App Store screenshots

```sh
Scripts/appstore-screenshots.sh                     # both devices, all scenes
Scripts/appstore-screenshots.sh --device ipad --scenes 5,9 --manual 09 --keep-sim
```

Needs **Xcode 27 with an iOS 27 simulator runtime**: the shots show a real
Debian boot, which needs JSPI. With an older Xcode or no iOS 27 runtime the
script exits before it creates or downloads anything. It runs
`Scripts/fetch-distros.sh` and `xcodegen generate`, then for each device creates a
fresh simulator ("Unkernel Screenshots …"): iPhone 17 Pro Max (6.9",
1320×2868) and iPad Pro 13-inch (M5) (13", 2064×2752). It sets the status bar
to 9:41 with a full battery, and runs the `AppStoreScreenshots` UI test. At
each scene the test writes a `.ready` marker. The script then takes the PNG with
`xcrun simctl io <udid> screenshot`, so the status bar override shows. On
exit, including failures and Ctrl-C, it clears the override and deletes the
simulators (`--keep-sim` keeps them). Finally it checks every PNG's pixel size.

| # | File | Scene |
| --- | --- | --- |
| 01 | `boot` | Debian shell after boot |
| 02 | `os-release` | `cat /etc/os-release && uname -a` |
| 03 | `htop` | `apt-get install htop`, then `htop` (network) |
| 04 | `ssh` | `ssh -V` via the command-not-found installer; never connects anywhere |
| 05 | `settings` | Settings: distribution, network, memory |
| 06 | `offline` | Network off, restart, a local command |
| 07 | `distro-chooser` | First-launch distro chooser: **skipped until JAR-318 lands** |
| 08 | `machines` | Machines list: **skipped until JAR-319 lands** |
| 09 | `ipad-split` | iPad only: landscape. Split View can't be scripted, so pass `--manual 09` and arrange Split View by hand when the script pauses |

Output is `appstore-screenshots/iphone-6.9/NN-name.png` and
`appstore-screenshots/ipad-13/NN-name.png`. The scenes type only guest
commands, with the default hostname and prompt: no credentials, hosts or host
paths. Without `UK_SHOT_DIR` the test class skips itself, so CI's
`xcodebuild test` is unchanged.

### App Review notes (guideline 2.5.2)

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
  `exited`, `error`, `ctrl`, `log`, `diskError`, `openURL` (a tapped link), `net` (socket operations),
  and for copy and paste `selection {has}`, `selectMode {on}` and
  `editMenu {x, y, hasSelection}`.
- **Native to page:** `callAsyncJavaScript` with typed arguments calls
  `window.UK.input/key/setCtrl/paste/selection/selectAll/setSelectMode/clearSelection/screenText/setFontSize/refit/focus/blur/sync/stats/netStats`,
  and `window.UKNet.event/resolved` for sockets (called synchronously so a
  connection's chunks stay in order). Settings reach the page at load through a
  `window.UK_CONFIG` user script: `{fontSize, persist, distro, network, forceTerminal}`.

Machine: one CPU, running inline on the page's thread (`cpus: 1`, no
`worker`). Guest RAM is chosen by the app per device (see Memory), not by
the SDK.

### Memory

**What uses memory.** The guest's RAM is one `WebAssembly.Memory`. The SDK
creates it with `initial` equal to `maximum`, so the size is fixed for the
run. It lives in WebKit's web content process. iOS kills that process (jetsam)
when its footprint passes a per-device limit, which is far below physical RAM
and lower on iPad relative to RAM. Pages count toward the footprint once the
guest touches them, and Linux uses all free RAM as page cache, so a busy guest
grows toward its full size. Nothing is returned until the kernel stops.

**Measured, real kernel in Node 24** (`/tmp` scratch run, V8 rather than
WebKit, host RSS in MB):

| Distro, guest RAM | After boot | After reading the file system | After writing RAM/4 to /tmp |
| --- | --- | --- | --- |
| Debian 256 | 238 | 417 | 470 |
| Debian 384 | 242 | 411 | 590 |
| Debian 512 | 242 | 410 | 582 |
| Debian 768 | 247 | 425 | 601 |
| Debian 2048 | 265 | 457 | 625 |
| Debian 512 + zram | 251 | 427 | 604 |
| Alpine 256 | 222 | 230 | 296 |
| Alpine 2048 | 250 | 257 | 772 |

Debian boots and runs at every size from 256 up. The host footprint is a
roughly constant baseline plus whatever the guest has touched, capped by the
guest RAM size.

**Measured, WKWebView on the iOS 26.5 simulator** (`footprint` of the
WebContent process; DEBUG forced-terminal mode, since there's no JSPI):

| Page state | Footprint |
| --- | --- |
| Terminal page | 35 MB |
| Kernel compiled (first tier) | 87 MB |
| Plus 512 MiB of touched wasm memory | 548 MB |

Six Restarts in a row each got a **fresh WebContent process**: the old one
exited and the footprint stayed at about 548 MB, so there is no leak and no
double boot. Rotation causes **no** page reloads: one load across the whole
rotation UI test.

**What the SDK would pick by itself**, measured in WKWebView:

| | iPhone simulator | iPad simulator (touch only) |
| --- | --- | --- |
| User agent | iPhone | Macintosh |
| `navigator.deviceMemory` | none | none |
| `pointer: coarse` | true | true |
| `autoMemoryMiB()` | 512 MiB ("mobile device") | 512 MiB ("mobile device") |

The theory that iPads get 2048 is therefore **refuted for a touch-only iPad**.
It still holds wherever the primary pointer reads as fine (for example a
trackpad; not measured, because the simulator can't do it). In that case
`isMobile()` is false and the guess is 2048. Either way the app no longer uses
the guess. Settings › Diagnostics shows the SDK's guess, the pointer queries,
the user agent, the requested and allocated guest RAM, memory warnings and
stops, so a device report answers this.

**Other memory, reasoned from the SDK source:**
- The distro image is read through the scheme handler in 256 KiB Range
  chunks. The SDK keeps every chunk it has read in a Map with no eviction, so
  that cache can grow to the image size (Debian 78 MB at worst; Alpine is
  prefetched whole, 4 MB). Natively the file is memory-mapped, which is clean
  memory, not footprint.
- The data disk's dirty blocks stay in page memory until `sync()`, which the
  page now runs every 20 s.
- xterm scrollback is now 3000 lines, about 12 bytes per cell (~4 MB at 120
  columns).
- The network bridge allows at most 128 connections with 512 KiB unacked
  each, and stops reading while the guest's window is full.

**Choice (`MemoryPolicy.swift`).** Never the SDK's guess. By physical memory:

| Device memory | ≤3 GB | 4 GB | 6 GB | 8 GB | more |
| --- | --- | --- | --- | --- | --- |
| iPhone | 256 | 384 | 512 | 768 | 1024 |
| iPad (conservative) | 256 | 256 | 256 | 384 | 512 |

- iPad sizes are deliberately low. Build 8 died on an iPad while still
  booting, and iPad web content processes share memory with multitasking and
  Stage Manager.
- The floor is 256 MiB for both distros. Debian and Alpine boot and run a
  shell at 256 (Node measurement above).
- Alpine never goes above 512, since more only feeds the page cache. On iPad
  it simply follows the iPad tier.
- `memoryFallbackMiB` lists every smaller option, so a failed allocation steps
  down instead of failing.
- CPUs stay at 1: SMP needs a cross-origin isolated page, which WKWebView does
  not give custom-scheme pages (measured earlier).

**Boot-time costs beyond guest RAM**, checked in the SDK and measured in
Node 24 (Debian, 384 MiB guest RAM):

| Option | At the shell prompt | Workload time | Workload peak | Decision |
| --- | --- | --- | --- | --- |
| JIT on | 242 MB | 12 s | 370 MB | on, except iPad at 256 MiB |
| JIT off | 171 MB | 39 s | 259 MB | |
| JIT + zram | 247 MB | 15 s | 330 MB | zram on everywhere |

The workload is a shell loop plus `ls -lR`, `find | sort | md5sum` and
`gzip`; Alpine shows the same shape.

- **JIT** (kwemu compiles hot guest code into small wasm modules, keeping up
  to 2048 of them; the SDK offers only on/off, no cache size): about +70 MB at
  boot, +110 MB at peak, and about 3× faster. It stays on except on iPad at
  the smallest size, where every MB counts. A boot-time kill steps down to
  exactly that size.
- **zram** (`zram: true`): no measurable boot cost. The SDK documents that it
  only takes memory for what is swapped out. Peak was lower under load, and
  the host footprint can't grow past the fixed wasm memory anyway. It stays on.
- **Data disk:** no `size` is passed. The bundled template is 17 KB of
  kwsparse, and the disk lives in IndexedDB. Only blocks the guest dirtied are
  held in page memory, and only until the next `sync()` (every 20 s). Nothing
  to change.
- **Distro image cache:** chunks are kept without eviction, at most the image
  size (see above). It isn't configurable from outside the SDK.

Settings › Memory offers Auto (with the recommendation for this device) or
256–2048 MiB, applied at the next restart. Diagnostics shows the JIT state,
kills during boot, and the last stop.

**Recovery (`RecoveryPolicy.swift`).** When iOS kills the web content process:

1. **During boot** (before the machine reports running): the app boots again
   right away with guest RAM **one step lower**, and with the JIT off once it
   reaches 256 on iPad. That's at most 3 boots per app launch. If the kill
   happens at 256, or on the third boot, the app shows the "Out of memory"
   card once, saying it happened during boot, instead of looping. The
   step-down is a temporary override, shown in Settings with "Use the Chosen
   Size Again".
2. **While running:** the app restarts the machine once with the same memory.
   The page sends the terminal's recent contents (`@xterm/addon-serialize`,
   last 1000 lines, at most 1 MB) every 5 s when they change, and on
   backgrounding they are written to Application Support. After the restart
   they reappear above a dim "— iOS stopped the machine … —" line. A second
   kill within two minutes lowers memory one step and shows the card
   (Start Again / Open Settings).
3. `/data` is in IndexedDB and is synced every 20 s, and again on
   backgrounding and on iOS memory warnings, so little is lost.

Restart stops the kernel and loads about:blank before the new page, so the
old guest RAM is gone before the new kernel allocates its own.

Verified in the simulator:
- A real `kill -9` of the WebContent process while running auto-restarted the
  machine with the terminal restored; a second kill showed the card and
  stepped memory 1024 → 768.
- On an iPad simulator, simulated boot-time kills stepped 512 → 384 → 256
  automatically, then showed the card ("already at the smallest memory size").

DEBUG-only switches:
- `-UKSimulateMemoryKill SECONDS` takes the same path without a real kill;
  add `-UKSimulateBootKill YES` to treat it as a boot-time kill.
- `-UKDebugAllocMiB N` holds N MiB of touched wasm memory, standing in for
  guest RAM.
- `-UKDebugCompileKernel YES` compiles the kernel to measure the compile
  footprint.
- `-UKDebugRestartEvery SECONDS` presses Restart on a timer.

**Not measured:** real iOS 27 jetsam limits, the JIT and zram costs in WebKit (measured in Node only), the footprint of a booted guest
in WebKit, and the iPad with a trackpad.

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
  application-cursor aware, so vi/less work), `|` `~` `/` `-`, Select (a
  toggle: one-finger drags select instead of scrolling), Copy (enabled while
  there is a selection), Paste (a system `UIPasteControl`, so no "Allow Paste"
  alert), and hide keyboard. It is a plain view in our own window, pinned to
  `keyboardLayoutGuide`, and shown only above a software keyboard (hidden with
  a hardware keyboard). It has no gesture recognizers: key repeat uses
  `touchDown` / `touchUp*` / `touchCancel` with a timer that stops on rotation,
  hide, window change and deinit. **WebKit's own form bar (‹ › ✓) still shows
  between our bar and the keyboard on iPhone.** No public API hides it, and the
  private class swap that used to hide it was removed (see below).
- Copy and paste:
  - **Selecting.** xterm.js selects with a mouse only, so the page adds touch
    selection (`web/src/touchselect.ts`, no native gesture recognizers). Long
    press selects the word under the finger and enters selection mode. Dragging
    then extends the selection, scrolling into scrollback when the finger is
    in the top or bottom row. Lifting the finger shows the edit menu (Copy,
    Paste, Select All; Paste only when nothing is selected), presented by a
    `UIEditMenuInteraction` that is attached only while the menu is up. A tap
    clears the selection. Outside selection mode, scrolling and tap-to-focus
    are unchanged.
  - **Pasting.** Every paste ends in `window.UK.paste` → `sanitizePaste`
    (`web/src/paste.ts`) → `term.paste`, which brackets the paste when the
    guest asked for it. That covers the bar's paste control, the edit menu,
    the toolbar menu (via `VMController.pasteText`), and pastes WebKit performs
    itself (⌘V, the keyboard's Paste), whose `paste` event the page
    intercepts. `sanitizePaste` only removes bracketed-paste markers and turns
    CRLF into CR; `#` and every other character pass through unchanged.
    Pasting clears a sticky Ctrl (it used to survive and swallow the next key).
  - **⌘V is deliberately not an app shortcut.** `TerminalWebView.keyCommands`
    leaves it out, so WebKit does its native paste (no "Allow Paste" alert) and
    the page's `paste` listener in `web/src/main.ts` routes it to
    `window.UK.paste`. Adding a ⌘V key command as well would risk pasting twice.
- Links: http(s) URLs in the output and OSC 8 hyperlinks are tappable
  (`@xterm/addon-web-links` and `term.options.linkHandler`). The addon treats
  a URL the terminal soft-wraps as one link. When a program breaks a URL with
  real newlines (TUIs such as Claude Code), `web/src/links.ts` joins the rows
  if each one is full to the last column and the next starts with URL
  characters. A tap posts `openURL`. Native checks the URL again (`LinkPolicy`:
  http/https with a host, at most 8 KB) and opens it in an in-app Safari sheet
  (`SFSafariViewController`). The user can copy a sign-in page's code, tap
  Done and paste the code into the terminal. Only the host is logged.
- Hardware keyboards: xterm handles keys, including Ctrl. ⌘V pastes (once,
  through the path above), ⌘C copies the selection (and does nothing without
  one; it never sends ^C), ⌘A selects all. App shortcuts: ⌘+ / ⌘− / ⌘0 change
  the text size, ⌘. sends Esc.
- Toolbar: smaller and larger text (saved in UserDefaults), and a menu with
  Paste, Copy (the selection, or the screen if nothing is selected), Copy
  Screen, Select Text, Show Keyboard and Restart Machine.
- Settings: text size, distro picker and the running image, network toggle and
  live counters, machine info (kernel version, CPUs, memory), Keep Changes
  toggle, Erase Saved Data, diagnostics (JSPI,
  secure context, isolation, workers, IndexedDB, Range, storage, boot time,
  log), and links.
- Acknowledgements: the app's own license (GPL-2.0-or-later, the repository
  link and `LICENSE`) and the written source offer (`SOURCE-OFFER.md`, with the
  app version and a mail link) at the top; the GPL-2.0 notice for the Linux
  kernel and unkernel kernel, with the exact source (commit and release links),
  the offer in its footer, and the full GPL text; MIT texts for the unkernel
  SDK, xterm.js and its fit, serialize and web-links addons; the release's
  `THIRD-PARTY.md` (BusyBox, Debian, Alpine and others); Debian and Alpine
  notices (per-package licenses in `/usr/share/doc/*/copyright`, the Debian
  trademark note); and per distro a searchable "Packages (N)" list (name,
  version, license, source package) whose detail shows the selectable source
  URLs, parsed from the bundled TSV by `PackageManifest`.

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

## Privacy / crash reports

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

## Licensing

The app's own code (everything in this repository that Jarobe Labs wrote:
`App/Sources`, `Driver`, `Tests`, `web/src`, `Scripts`) is **GPL-2.0-or-later**: see
[`LICENSE`](LICENSE). Each such file carries
`SPDX-License-Identifier: GPL-2.0-or-later`. Generated or vendored output
(`App/Web/`, `App/Resources/Licenses/`) carries no header.

What the app bundles:

| Component | License | Source |
| --- | --- | --- |
| `unkernel.wasm` (Linux kernel + unkernel kernel code) | GPL-2.0 | <https://github.com/pithings/unkernel/tree/e33fa0cd7c874eda0f3d586eb58832b14ccea7b1> (release [`v0.3.0-261208-e33fa0c`](https://github.com/pithings/unkernel/releases/tag/v0.3.0-261208-e33fa0c)) |
| unkernel SDK (JavaScript, in `app.js`) | MIT | same commit |
| xterm.js, @xterm/addon-fit, @xterm/addon-serialize | MIT | <https://github.com/xtermjs/xterm.js> (versions in `web/package-lock.json`) |
| Debian 13 image `debian-13.7-f690ed220a14dcec` | per package | [`debian-13-packages.tsv`](App/Resources/Licenses/debian-13-packages.tsv): license, source package and version, snapshot.debian.org / sources.debian.org links |
| Alpine 3.24 image `alpine-3.24.4-aec4c39d8fbadfdc` | per package | [`alpine-3.24-packages.tsv`](App/Resources/Licenses/alpine-3.24-packages.tsv): license, aports origin and commit ([aports `v3.24.4`](https://gitlab.alpinelinux.org/alpine/aports/-/tree/v3.24.4)) |

Debian is a registered trademark of Software in the Public Interest, Inc.
[`NOTICE`](NOTICE) summarises this. The written offer for the complete
corresponding source of every GPL and LGPL component (GPL-2.0 §3(b)) is
[`SOURCE-OFFER.md`](SOURCE-OFFER.md). All of it is shown in the app under
Settings › Acknowledgements.

### App Store distribution

As the copyright holder of the code Jarobe Labs owns in this repository,
Jarobe Labs grants this additional permission, in the manner of
[iSH](https://github.com/ish-app/ish):

> As an additional permission under GPL-2.0-or-later, you may distribute this
> program, or works based on it, through the Apple App Store and other app
> stores whose terms of service impose usage rules or digital rights
> management on the copies they distribute, provided that the corresponding
> source code of the program is made available under the GNU General Public
> License (for example under the terms of `SOURCE-OFFER.md`). This permission
> applies only to code whose copyright Jarobe Labs holds.

This permission does not, and cannot, extend to the kernel (`unkernel.wasm`)
or to any other third-party GPL or LGPL component the app bundles, including
the packages in the Debian and Alpine images. Those are distributed under
their own licenses, and nothing in the app's terms of use or its EULA
restricts the rights the GPL or LGPL gives you for them.

Whether to publish a custom App Store Connect EULA (instead of Apple's
standard one) is Patrick's decision and is not part of this change. This
section is not legal advice.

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

- **test** (PRs and pushes to `main`; test jobs are serialised machine-wide
  through the `mac-mini-simulator` concurrency group): reclaim disk (the runner's disk is nearly full),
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
  4. Archive (Release). The build number is `git rev-list --count HEAD`, and
     `SENTRY_DSN` comes from the repo secret.
  5. Export with the generated manual exportOptions (`destination: upload`),
     which uploads to TestFlight.
  6. Run `distribute_testflight.py --bundle-id dev.jarobe.unkernel`.
  7. Clean up the key, keychain, venv and DerivedData.

Secrets used: `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8`,
`APPLE_DISTRIBUTION_CERT_P12`, `APPLE_DISTRIBUTION_CERT_PASSWORD`, and
`SENTRY_DSN`. `SENTRY_DSN` is a repo secret holding the DSN of Sentry project
`jarobe/unkernel-ios`, and only the archive step reads it. If it is unset,
the build still ships, with a warning, but crash reports and shake-to-report
are off (see "Privacy / crash reports").

The default TestFlight build has no App Groups or other entitlements. The ASC API cannot create app
groups, so adding one would need a manual developer-portal step. The bundle ID
is registered automatically, but the App Store Connect *app record* for
`dev.jarobe.unkernel` (team `93ULHT2WRG`) must exist before the first upload.
The committed `exportOptions.plist` (the same as textvault's) is only for local
`-exportArchive`; CI uses the generated manual one.

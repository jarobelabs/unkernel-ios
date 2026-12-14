# Architecture

How Unkernel for iPhone and iPad is put together. Everything below describes
what is in `main`. Where a statement was measured, the section says where
(Node, the iOS simulator, or a device) and what was **not** measured.

Related: [Memory](MEMORY.md) · [Telemetry](TELEMETRY.md) · [Releasing](RELEASING.md) · [App Store](APP_STORE.md)

## In one paragraph

The app is a SwiftUI shell around one `WKWebView`. The web view loads a
bundled page from a custom `unkernel://app/` URL scheme. The page runs the
[unkernel](https://github.com/pithings/unkernel) SDK, which boots a Linux
kernel compiled to WebAssembly, with a Debian 13 or Alpine 3.24 root file
system (EROFS images in the bundle), and draws the console in
[xterm.js](https://xtermjs.org). Nothing is fetched to render the app, so it
starts offline. Real network access for the guest is provided by the app
itself: the page's network backend forwards each guest TCP connection to
`NWConnection` sockets in Swift (see Network below).

The kernel needs WebAssembly JSPI (`WebAssembly.Suspending` /
`WebAssembly.promising`), which WebKit ships from version 27. On anything
older the app shows the "Requires iOS 27 or later" screen
(`UnsupportedView`) and lists what `checkSupport()` found missing.

## Machines (JAR-319)

The app keeps a catalog of machines (`Core/Machine.swift`, `MachineStore`),
each with its own name, distro and persistent WebKit data store keyed by its
UUID. The machine migrated from a single-machine install keeps the default
store, so its original IndexedDB disk stays reachable. Terminal snapshots are
keyed by machine UUID. The Machines list (`Views/MachinesView.swift`) supports
creating, renaming, switching and deleting machines; the catalog and selection
survive relaunch. Switching machines and restarting flush the disk, stop the
guest, retire the page and close its sockets before booting a fresh web view.
Deleting a machine or using Settings › Erase Saved Data clears that machine's
disk and snapshot. Distro is chosen when a machine is created.

## Component diagram

```
SwiftUI (ContentView, Settings, Acknowledgements, UnsupportedView, BootOverlay)
   │  @Observable VMController  ── phase, ctrl state, diagnostics, log
   ▼
TerminalHostView ── TerminalWebView (WKWebView, ⌘ shortcuts)
   │                 KeyboardAccessoryBar (our view, above the keyboard)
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
  `bootPhase`, `guestReady`, `mem`, probe progress/results, `exited`, `error`,
  `ctrl`, `log`, `diskError`, `openURL` (a tapped link), `net` (socket operations),
  and for copy and paste `selection {has}`, `selectMode {on}` and
  `editMenu {x, y, hasSelection}`.
- **Native to page:** `callAsyncJavaScript` with typed arguments calls
  `window.UK.input/key/setCtrl/paste/selection/selectAll/setSelectMode/clearSelection/screenText/setFontSize/refit/focus/blur/sync/stats/netStats/backgroundHeartbeat`,
  and `window.UKNet.event/resolved` for sockets (called synchronously so a
  connection's chunks stay in order). Settings reach the page at load through a
  `window.UK_CONFIG` user script: `{fontSize, persist, distro, network, forceTerminal}`.

Machine: one CPU, running inline on the page's thread (`cpus: 1`, no
`worker`). Guest RAM is chosen by the app per device (see [MEMORY.md](MEMORY.md)), not by
the SDK.

## Distributions

Debian 13 is the default, as on unkernel.dev; Alpine 3.24 is the alternative
(Settings › Distribution, applied at the next restart). Both images are
bundled and served by the scheme handler with Range support. The SDK reads them
lazily: `Data(contentsOf:options: .alwaysMapped)` maps the 78 MB file, and only
the ranges the guest touches are paged in. A Range probe against
`debian.erofs` returns `206 bytes 1024-1031/77791232` in the simulator. Each
distro keeps its own changes on the persistent disk under
`/data/distros/<name>/`. If `debian.erofs` is missing from a dev build, the app
boots Alpine and shows why.

## Network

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
the web content process, the app records the phase and numeric memory proxies;
public WebKit API supplies no reason, so the default label is "stopped
unexpectedly" unless independent memory evidence exists. `running` means the
kernel entered; a separate `guestReady` signal marks a prompt, first input, or
the 120-second fallback. Going to the background records a heartbeat and
flushes the disk.

## Serving the web build: custom scheme, not a loopback server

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

## Native UI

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
  the keyboard boundary, and shown only above a software keyboard (hidden with
  a hardware keyboard). The host uses `keyboardLayoutGuide` in portrait and on
  iPad. In iPhone landscape it uses the keyboard frame's intersection with the
  host when available and trims the bar's vertical padding to reserve a
  44-point terminal touch area when space allows. It has no gesture recognizers.
  Key repeat uses `touchDown` / `touchUp*` / `touchCancel` with a timer that stops on rotation,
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

## USB serial (JAR-339)

Opt-in (`UK_DRIVERKIT=1`, `project-driverkit.yml`) until Apple grants the
entitlements (JAR-338). The user-facing side is in the README's "USB devices
(DriverKit)".

```
USBSerialManager (@Observable: status, devices, events, open)
  └ USBSerialTransport ── IOKitUSBSerialTransport   (driver builds, on device)
       │                  UnsupportedUSBSerialTransport
       └ USBSerialPort ── USBSerialDriverPort (actor) ── USBSerialChannel
                                                           │ user client
Driver/   UnkernelUSBUserClient ── UKSerialPort ── UnkernelUSBDriver ── USB
          Protocol/ (descriptors, chip requests, baud, buffers, port state)
```

- `Core/` holds everything that needs no IOKit, so it is tested against a fake
  transport and channel. The live classes in `App/Sources/USB/` only translate.
- `Driver/Shared/UnkernelUSBABI.h` is the contract between app and driver. The
  driver treats every argument as untrusted: the dispatch table fixes each
  call's shape and the handlers check the values.
- `Driver/Protocol/` is header-only C++ without DriverKit, compiled into the
  driver and into `Tests/USBProtocolTests`. Its expected bytes follow the Linux
  usb-serial and cdc-acm drivers and the CDC PSTN specification; no code is
  copied from them.
- The driver and its clients share one dispatch queue, so there are no locks.
  A pending call is taken from its slot once, by completion, close or unplug.
- Reads never block in a call: `WaitForData` completes when bytes are buffered,
  then `Read` drains them. The driver only reads from USB while it has room.
- iPadOS has no API for a driver's on/off state, so the live transport reports
  "unknown" until a service appears. The M-series rule
  (`Core/USBHardwareSupport.swift`) goes by model identifier and excludes the
  known A-series iPads; add new A-series models there.
- The iOS SDK ships IOKit headers but no Swift module, hence the bridging header.

## Rotation crash (TestFlight build 8) and the DEBUG bypass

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

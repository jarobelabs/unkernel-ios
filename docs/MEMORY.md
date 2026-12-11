# Memory

Related: [Architecture](ARCHITECTURE.md) · [Troubleshooting in the README](../README.md#troubleshooting) · [Telemetry](TELEMETRY.md)

> **Status (JAR-342, in progress).** On 2026-12-10 an M2 iPad kept stopping the
> machine at every size, including 256 MiB, where the JIT was already off. The
> app's kill-recovery logic described below is what is in `main` today
> (build 23/24), and it did **not** hold on that iPad. JAR-342 is the Linear
> issue for detecting boot completion correctly, remembering the last working
> size, labelling stops accurately and adding memory instrumentation. Nothing
> in it has merged as of this writing, so treat the tiers below as current
> behaviour, not as a verified safe limit. The real WebContent limit on iPad
> has **not been measured**.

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

# Memory

Related: [Architecture](ARCHITECTURE.md) · [Troubleshooting in the README](../README.md#troubleshooting) · [Telemetry](TELEMETRY.md)

> **Status (JAR-342 implemented, device verification pending).** The app now
> distinguishes kernel entry from a usable guest, defaults an 8 GB iPad to
> 1024 MiB, records numeric memory proxies and boot phase on every WebContent
> termination, bounds terminal/cache costs, remembers sizes that worked, and
> labels a stop as memory only when evidence supports that. Patrick's M2 iPad
> still needs the device checklist from JAR-342; 1024 MiB is an estimate, not a
> measured iPad limit.

## What “booted” means

`createKernel()` resolves at the SDK's `start` stage, when wasm `_start` is
entered. Linux is not ready then. The bridge keeps `running` for that kernel
entry and separately sends `guestReady` at the first shell prompt/OpenRC/login
marker, the first user input, or after a 120-second fallback. Native records the
furthest phase reached: `compile`, `memory`, `start`, `kernel`, `userland`, or
`ready`. Any termination before `guestReady` is a boot termination.

## Footprint model and limits

Guest RAM is one fixed `WebAssembly.Memory` with `initial == maximum`. Host
pages are committed as the guest touches them and cannot be ballooned or
discarded. Linux page cache therefore pushes a busy guest toward the configured
size. The useful model is:

```
estimated WebContent footprint = 120 MB baseline
                               + guest touched high-water
                               + 2 × JIT compiled-module bytes
```

It is an estimate, displayed as such. It is not the WebContent process's real
footprint, which public WKWebView APIs do not expose.

Measurements and source limits used for decisions:

- Node 24 with the real kernel measured about 240–265 MB after boot across
  256–2048 MiB guests and 410–625 MB under load. JIT added about 70 MB at boot
  and 110 MB at peak. V8 is not JSC, so these are directional.
- WKWebView on the simulator measured 87 MB after kernel compilation and
  548 MB after touching a 512 MiB wasm memory.
- WebKit's [`MemoryFootprintMonitor.cpp`](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/MemoryFootprintMonitor.cpp)
  (main, October 2026) documents iOS
  WebContent limits as a 1.5 GB soft / 2 GB hard limit or the global Mach task
  limit. Desktop-class iPads use the task limit. A WebKit engineer described an
  8 GB iPad limit as “in the 4GB+ range” in [WebKit bug
  268816](https://bugs.webkit.org/show_bug.cgi?id=268816) (2024).
- The primitive Gigacage shared by wasm/typed arrays was described as 2 GB on
  iOS in 2024; WebKit main's
  [`Gigacage.h`](https://github.com/WebKit/WebKit/blob/main/Source/bmalloc/bmalloc/Gigacage.h)
  now budgets 16 GB. The installed iPadOS value is not known, so 2048 MiB
  remains unsafe.
- Increased-memory-limit and extended-virtual-addressing entitlements affect
  the app process, not WKWebView's separate WebContent process. No entitlement
  is added.

A 256–512 MiB guest is therefore not, by itself, credible evidence that an 8 GB
iPad hit a multi-gigabyte process limit. JSC/WebKit crashes, WebKit's monitor,
jetsam, and suspension all arrive through the same public delegate callback.

## Defaults and remembered results

Physical-memory tiers are:

| Device | ≤4 GB | about 6 GB | ≥8 GB |
| --- | ---: | ---: | ---: |
| iPad | 512 | 768 | 1024 |
| iPhone | unchanged: 256 at 3 GB, 384 at 4 GB, 512 at 6 GB, 768 at 8 GB, 1024 above |

Alpine follows the iPad tier and is capped at 1024 MiB. JIT is on by default.
1536 and 2048 are marked “may be stopped by iOS.” A choice above a failed probe
or recorded memory stop is marked “stopped before on this device.”

For each `(hw.machine, iOS major, distro, JIT on/off)`, the app stores:

- `lastGoodMiB`, after `guestReady` plus ten stable minutes, or one real key,
  paste, or keyboard-bar input after the ready guest has run for 30 seconds;
- `lastBadMiB` and time, only for a stop with memory evidence.

`lastGoodMiB` caps Auto only while valid current-build `lastBadMiB` evidence
exists at or below the device tier. Merely choosing a small fixed size and using
it successfully does not pin Auto. Last-bad evidence expires after seven days
or an app-build change; a different iOS major naturally has a different key.
Terminal protocol replies are not user activity, and the page sends at most one
activity message per boot.

## Honest stop classification and recovery

The default label is **stopped unexpectedly**. “Ran out of memory” / memory
classification requires at least one of:

- an iOS memory warning in the previous 60 seconds;
- estimated footprint at or above 60% of the conservative ceiling estimate;
- a memory-probe WebContent failure.

The record includes time since kernel entry and readiness, app/scene state and
time in that state, thermal state, recent warnings, the app process's
`os_proc_available_memory()`, boot phase, configured RAM/JIT, and the last
heartbeat. No terminal content is included.

An unexpected foreground stop retries at the same RAM with JIT off for one
boot; readiness clears that override, and an app-build change clears any stale
override. A background WebContent stop does not turn JIT off. A second unexpected
stop at that size within ten minutes with JIT already off is treated as memory.
A memory stop jumps to the largest known-good size below it, otherwise directly
to the device default; below the default it halves toward 256 MiB. The second
memory stop without a known-good size reaches the floor. A single stop after a
known-good run longer than ten minutes still gets one same-size restart.
Recovery persists an absolute MiB ceiling, not a relative step count, so
marking a recovered size good cannot lower it again on the next boot. When the
three-boot attempt limit is reached, the stopped card saves the next lower size
(down to 256 MiB); readiness and a manual Restart reset the attempt counter.
Settings retains **Use the Chosen Size Again** and shows the last size that
worked.

## Heartbeat and bounded non-guest memory

Every five seconds, and once before backgrounding, the page reports numeric
proxies only:

- fixed wasm bytes and `/proc/meminfo`'s `MemTotal - MemFree` high-water
  (sampled no more than every 30 seconds; JavaScript never scans wasm memory);
- JIT live/max-live/retained/bytes/failed/refused;
- distro-image cache chunks/bytes, xterm pending bytes, scrollback rows,
  snapshot bytes, `performance.memory` when present, and boot phase.

Output is batched once per animation frame. At 4 MiB pending, later output is
dropped and one `[output skipped]` marker is written. Scrollback is at most 1000
rows and approximately 4 MB of cells. Periodic snapshots are at most 300 rows /
256 KB, no more often than every ten seconds, and only after one quiet second.
Explicit snapshots for switching, Restart, and backgrounding bypass the time
and quiet-period throttle. SDK logs
are capped at 200 per boot in the page; native keeps 400 lines with each line
truncated to 500 characters. The distro opens with prefetch disabled. On exit,
the VM reference, output queue, timers, and native network connections are
released. On guest exit, queued output and the final machine-status line are
flushed through xterm's write callback before the queue is cleared. The SDK
does not expose a configurable JIT retained limit; changing
that remains an upstream TODO.

Diagnostics shows current/all-time estimated and touched peaks (including the
guest size), the last five of twenty termination records, current history, boot
phase, and the formula above. Sentry receives a fixed breadcrumb and non-fatal
`webcontent_terminated` event containing the same safe numeric/enumerated data.

## App-process watchdog kills (UNKERNEL-IOS-4)

A Sentry `WatchdogTermination` means iOS killed the **app process**, not
WebContent, so `RecoveryPolicy` never sees it and the event has no stack. To
tell a host-side jetsam from the guest's WebContent cost, every `vm.state`
change, every boot-phase advance (`vm.phase`: compile … ready) and every
memory warning (`device.memory`) carries a numeric `MemoryContext`: the app's
`phys_footprint` (`task_vm_info`, what jetsam compares to the limit) and
`os_proc_available_memory()` in MB, guest MiB, distro, JIT, boot phase, and
the last heartbeat's touched/estimated WebContent MB. The same values are kept
as the scope's `vm` context and refreshed on each five-second heartbeat, so a
watchdog event reports the last values from at most one heartbeat before the
kill. On a device, compare `host_footprint_mb + host_available_mb` (the app
limit) with the last footprint, and check Analytics Data for a `JetsamEvent`
naming `Unkernel` versus `com.apple.WebKit.WebContent`.

## Measure memory limit

Release builds expose **Settings › Diagnostics › Measure memory limit…**. The
probe compiles the real kernel without booting Linux, tries one fixed wasm
memory at 2048, then 1536, then 1024 MiB, and touches it in 64 MiB steps (one
byte per 16 KiB page). Native synchronously persists the last completed step.
It runs an idle pass, then creates a fresh web view for a second pass while 20
MB goes through the real bounded xterm path. Flood data is fed only as pending
bytes drain, so none of that 20 MB is discarded by the 4 MiB queue limit. After
a WebContent death, the next launch converts the persisted running pass to a
finished failed result at its last touched boundary. Compile failure,
unsupported WebAssembly, Restart, and machine switch also end the probe and
clear its request flag. Success reports the top reached in both passes. Choose
below 80% of the measured boundary.

DEBUG `-UKSimulateMemoryKill SECONDS` supplies memory evidence by default. Add
`-UKSimulateUnexpectedKill YES` to exercise the unexpected-stop/JIT-off path;
`-UKSimulateBootKill YES` still forces boot-phase classification.

The definitive diagnosis remains an iPad Analytics Data `JetsamEvent` or
`com.apple.WebKit.WebContent` crash log near the stop time.

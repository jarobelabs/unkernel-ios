// SPDX-License-Identifier: GPL-2.0-or-later
import test from "node:test";
import assert from "node:assert/strict";
import { MIN_USER_ACTIVITY_RUN_MS, UserActivityGate, detectGuestReady, heartbeatPayload, parseMeminfo } from "../src/memory";

test("detects Debian shell prompt after init", () => {
  const output = "[    0.1] Run /init as init process\r\nDebian GNU/Linux 13 unkernel ttyS0\r\nroot@unkernel:~# ";
  assert.equal(detectGuestReady(output, "debian"), true);
});

test("detects Alpine OpenRC and prompt output", () => {
  assert.equal(detectGuestReady("Run /init as init process\n * Starting local ...\nWelcome to Alpine Linux 3.24\nlocalhost:~# ", "alpine"), true);
  assert.equal(detectGuestReady("Run /init as init process\nloading modules\n", "alpine"), false);
});

test("detects common prompts without relying on a welcome banner", () => {
  assert.equal(detectGuestReady("root@unkernel:~# ", "debian"), true);
  assert.equal(detectGuestReady("localhost:~# ", "alpine"), true);
  assert.equal(detectGuestReady("user@host:~$ ", "debian"), true);
  assert.equal(detectGuestReady("root@unkernel:~# \nstill booting", "debian"), false);
});

test("user activity waits for ready and a minimum run, then reports once", () => {
  const gate = new UserActivityGate();
  assert.equal(gate.shouldReport(100_000), false);
  gate.ready(1_000);
  assert.equal(gate.shouldReport(1_000 + MIN_USER_ACTIVITY_RUN_MS - 1), false);
  assert.equal(gate.shouldReport(1_000 + MIN_USER_ACTIVITY_RUN_MS), true);
  assert.equal(gate.shouldReport(1_000 + MIN_USER_ACTIVITY_RUN_MS + 1), false);
});

test("heartbeat payload has the stable numeric shape", () => {
  const payload = heartbeatPayload({
    wasmBytes: 1024 * 1048576, guestTouchedBytes: 400 * 1048576,
    jit: { live: 4, maxLive: 7, retained: 2, bytes: 1000, failed: 1, refused: 3 },
    imageChunks: 8, imageCacheBytes: 2 * 1048576, xtermPendingBytes: 12,
    scrollbackRows: 100, snapshotBytes: 55, performanceMemory: { usedJSHeapSize: 90, totalJSHeapSize: 120 }, phase: "ready",
  });
  assert.deepEqual(Object.keys(payload).sort(), ["estimatedFootprintBytes", "guestTouchedBytes", "image", "jit", "performance", "phase", "terminal", "type", "wasmBytes"]);
  assert.equal(payload.type, "mem");
  assert.equal(payload.phase, "ready");
  assert.equal(payload.estimatedFootprintBytes, 120 * 1048576 + 400 * 1048576 + 2000);
  assert.equal("text" in payload, false);
});

test("parses proc meminfo without touching wasm", () => {
  assert.deepEqual(parseMeminfo("MemTotal:       1000 kB\nMemFree:         400 kB\n"), { totalBytes: 1024000, freeBytes: 409600 });
});

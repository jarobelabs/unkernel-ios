// SPDX-License-Identifier: GPL-2.0-or-later

export type BootPhase = "compile" | "memory" | "start" | "kernel" | "userland" | "ready";

const ANSI = /\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07]*(?:\x07|\x1b\\))/g;

export function cleanConsole(text: string): string {
  return text.replace(ANSI, "").replace(/\r/g, "");
}

/** Pure readiness check used by the streaming detector and node tests. */
export function detectGuestReady(output: string, distro: string): boolean {
  const text = cleanConsole(output);
  const lines = text.split("\n");
  const init = lines.findIndex((line) => /(?:^|\s)\/init(?:\s|$)/.test(line));
  const afterInit = init >= 0 ? lines.slice(init + 1) : lines;
  if (/[#$] $/.test(afterInit.at(-1) ?? "")) return true;
  if (distro === "alpine" && afterInit.some((line) => /Welcome to Alpine Linux|alpine login:|Starting local/i.test(line))) return true;
  if (distro === "debian" && afterInit.some((line) => /Debian GNU\/Linux|debian login:|Reached target.*Multi-User/i.test(line))) return true;
  return afterInit.some((line) => /(?:OpenRC|login:)\s*$/i.test(line));
}

export const MIN_USER_ACTIVITY_RUN_MS = 30_000;

/** Reports at most one genuine user gesture after a ready guest stayed up long enough. */
export class UserActivityGate {
  private readyAt: number | null = null;
  private sent = false;

  ready(now: number): void { this.readyAt = now; }

  shouldReport(now: number): boolean {
    if (this.sent || this.readyAt === null || now - this.readyAt < MIN_USER_ACTIVITY_RUN_MS) return false;
    this.sent = true;
    return true;
  }
}

export class GuestReadyDetector {
  private decoder = new TextDecoder();
  private tail = "";
  constructor(private readonly distro: string) {}

  push(bytes: Uint8Array): boolean {
    this.tail = (this.tail + this.decoder.decode(bytes, { stream: true })).slice(-32_768);
    return detectGuestReady(this.tail, this.distro);
  }
}

export type HeartbeatInput = {
  wasmBytes: number;
  guestTouchedBytes: number;
  jit?: Partial<{ live: number; maxLive: number; retained: number; bytes: number; failed: number; refused: number }>;
  imageChunks: number;
  imageCacheBytes: number;
  xtermPendingBytes: number;
  scrollbackRows: number;
  snapshotBytes: number;
  performanceMemory?: Partial<{ usedJSHeapSize: number; totalJSHeapSize: number }> | null;
  phase: BootPhase;
};

export type HeartbeatPayload = {
  type: "mem";
  wasmBytes: number;
  guestTouchedBytes: number;
  estimatedFootprintBytes: number;
  jit: { live: number; maxLive: number; retained: number; bytes: number; failed: number; refused: number };
  image: { chunks: number; bytes: number };
  terminal: { pendingBytes: number; scrollbackRows: number; snapshotBytes: number };
  performance: { usedBytes: number; totalBytes: number } | null;
  phase: BootPhase;
};

const number = (value: unknown): number => Number.isFinite(Number(value)) ? Math.max(0, Number(value)) : 0;

/** Builds the stable, terminal-content-free bridge payload. */
export function heartbeatPayload(input: HeartbeatInput): HeartbeatPayload {
  const jit = {
    live: number(input.jit?.live), maxLive: number(input.jit?.maxLive), retained: number(input.jit?.retained),
    bytes: number(input.jit?.bytes), failed: number(input.jit?.failed), refused: number(input.jit?.refused),
  };
  return {
    type: "mem",
    wasmBytes: number(input.wasmBytes),
    guestTouchedBytes: number(input.guestTouchedBytes),
    estimatedFootprintBytes: 120 * 1048576 + number(input.guestTouchedBytes) + Math.round(jit.bytes * 2),
    jit,
    image: { chunks: number(input.imageChunks), bytes: number(input.imageCacheBytes) },
    terminal: {
      pendingBytes: number(input.xtermPendingBytes), scrollbackRows: number(input.scrollbackRows), snapshotBytes: number(input.snapshotBytes),
    },
    performance: input.performanceMemory ? {
      usedBytes: number(input.performanceMemory.usedJSHeapSize), totalBytes: number(input.performanceMemory.totalJSHeapSize),
    } : null,
    phase: input.phase,
  };
}

export function parseMeminfo(text: string): { totalBytes: number; freeBytes: number } | null {
  const read = (name: string) => Number(new RegExp(`^${name}:\\s+(\\d+)\\s+kB`, "m").exec(text)?.[1] ?? NaN) * 1024;
  const totalBytes = read("MemTotal"), freeBytes = read("MemFree");
  return Number.isFinite(totalBytes) && Number.isFinite(freeBytes) ? { totalBytes, freeBytes } : null;
}

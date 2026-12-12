// SPDX-License-Identifier: GPL-2.0-or-later
// The page the Unkernel iOS app loads into its WKWebView: an xterm.js terminal
// wired to an unkernel kernel (Linux compiled to WebAssembly) booting the
// bundled Alpine image. Everything it loads is served by the app itself
// (see App/Sources/Web/); nothing here touches the network.
//
// Native <-> page bridge:
//   page -> native: window.webkit.messageHandlers.uk.postMessage({ type, ... })
//   native -> page: window.UK.<method>(...) via callAsyncJavaScript
import "./style.css";
import { Terminal, type IBufferCell, type ILink } from "@xterm/xterm";
import { FitAddon } from "@xterm/addon-fit";
import { SerializeAddon } from "@xterm/addon-serialize";
import { WebLinksAddon } from "@xterm/addon-web-links";
import { BootError, autoMemoryMiB, checkSupport, createKernel, isMobile, openDistroDisk, type BootProgress, type KernelInstance } from "unkernel/web";
import { nativeBackend } from "./nativenet";
import { sanitizeSize } from "./termsize";
import { sanitizePaste } from "./paste";
import { attachTouchSelection } from "./touchselect";
import { MAX_JOINED_ROWS, continuesHard, findHardWrappedLinks, type Row } from "./links";
import { GuestReadyDetector, UserActivityGate, cleanConsole, heartbeatPayload, parseMeminfo, type BootPhase } from "./memory";

type Config = {
  /** Terminal font size in CSS px. */
  fontSize: number;
  /** Attach the persistent data disk (IndexedDB); false keeps every change in memory. */
  persist: boolean;
  /** Guest memory in MiB; 0 lets the SDK pick (autoMemoryMiB(), 512 on phones). */
  memoryMiB: number;
  /** Distro image to boot, served next to index.html: "debian" or "alpine". */
  distro: string;
  /** Give the guest a network through the app's native sockets (nativenet.ts). */
  network: boolean;
  /** DEBUG builds only (native sets it from -UKForceTerminal): show the terminal even without JSPI. */
  forceTerminal: boolean;
  /** Smaller sizes to try if allocating memoryMiB fails (native MemoryPolicy). */
  memoryFallbackMiB: number[];
  /** Compressed swap in guest RAM (SDK zram option). */
  zram: boolean;
  /** kwemu's JIT tier (native MemoryPolicy.jitEnabled: off on iPad at the smallest memory). */
  jit: boolean;
  /** Terminal contents saved before iOS stopped the last machine (xterm serialize format), or null. */
  restoreScreen: string | null;
  /** The line shown under the restored contents. */
  restoreNote: string | null;
  /** DEBUG only: allocate and touch this much WebAssembly memory in terminal-only mode (leak probe). */
  debugAllocMiB: number;
  /** DEBUG only: compile unkernel.wasm in terminal-only mode (measures JSC's compile footprint). */
  debugCompileKernel: boolean;
  /** Release diagnostics probe: compile, allocate/touch memory, but never boot Linux. */
  memoryProbe: boolean;
  /** A probe page runs exactly one pass; native creates a fresh page for the flooded pass. */
  memoryProbePass: "idle" | "flooded";
};

declare global {
  interface Window {
    UK_CONFIG?: Partial<Config>;
    UK: typeof api;
    webkit?: { messageHandlers?: Record<string, { postMessage(m: unknown): void }> };
  }
}

const config: Config = {
  fontSize: 14,
  persist: true,
  memoryMiB: 0,
  distro: "debian",
  network: false,
  forceTerminal: false,
  memoryFallbackMiB: [],
  zram: false,
  jit: true,
  restoreScreen: null,
  restoreNote: null,
  debugAllocMiB: 0,
  debugCompileKernel: false,
  memoryProbe: false,
  memoryProbePass: "idle",
  ...(window.UK_CONFIG ?? {}),
};
if (!/^[a-z0-9]+$/.test(config.distro)) config.distro = "alpine";

function post(message: Record<string, unknown>): void {
  try {
    window.webkit?.messageHandlers?.uk?.postMessage(message);
  } catch {
    /* not in the app (a desktop browser): the console has it below */
  }
  if (!window.webkit?.messageHandlers?.uk) console.log("[uk]", message);
}

let sdkLogLines = 0;
let sdkLogDropped = 0;
const log = (line: string) => {
  if (sdkLogLines++ < 200) post({ type: "log", line: line.slice(0, 500) });
  else sdkLogDropped++;
};

// --- terminal -------------------------------------------------------------------

const term = new Terminal({
  fontFamily: 'ui-monospace, "SF Mono", Menlo, monospace',
  fontSize: config.fontSize,
  cursorBlink: true,
  // Recomputed after every resize: at most 1000 rows and about 4 MB of cells.
  scrollback: 1000,
  allowProposedApi: false,
  macOptionIsMeta: true,
  theme: {
    background: "#0b0e14",
    foreground: "#d8dee9",
    cursor: "#7fdbca",
    cursorAccent: "#0b0e14",
    selectionBackground: "#3b4252",
    black: "#1d2129", red: "#ef6b73", green: "#8fd18a", yellow: "#f2cc73",
    blue: "#6cb6ff", magenta: "#c49bff", cyan: "#7fdbca", white: "#d8dee9",
    brightBlack: "#5c6370", brightRed: "#ff8b92", brightGreen: "#a8e6a3", brightYellow: "#ffe08a",
    brightBlue: "#8ccaff", brightMagenta: "#d7b8ff", brightCyan: "#a3f0e0", brightWhite: "#ffffff",
  },
});
const fit = new FitAddon();
term.loadAddon(fit);
const serializer = new SerializeAddon();
term.loadAddon(serializer);
const host = document.getElementById("term")!;
term.open(host);

const OUTPUT_MAX = 4 * 1048576;
const outputQueue: Uint8Array[] = [];
let outputPendingBytes = 0;
let outputFrame = 0;
let outputSkipped = false;
let lastOutputAt = 0;
const encoder = new TextEncoder();

function clearOutputQueue(): void {
  outputQueue.length = 0;
  outputPendingBytes = 0;
  outputSkipped = false;
  if (outputFrame) cancelAnimationFrame(outputFrame);
  outputFrame = 0;
}

const outputDrainWaiters: Array<() => void> = [];

function resolveOutputDrain(): void {
  if (outputPendingBytes !== 0) return;
  for (const resolve of outputDrainWaiters.splice(0)) resolve();
}

/** One xterm write per animation frame, with backpressure accounting. */
function queueOutput(bytes: Uint8Array | string): void {
  const data = typeof bytes === "string" ? encoder.encode(bytes) : bytes.slice();
  lastOutputAt = performance.now();
  screenDirty = true;
  if (outputPendingBytes + data.byteLength > OUTPUT_MAX) {
    if (!outputSkipped) {
      outputSkipped = true;
      const marker = encoder.encode("\r\n[output skipped]\r\n");
      if (outputPendingBytes + marker.byteLength <= OUTPUT_MAX) {
        outputQueue.push(marker);
        outputPendingBytes += marker.byteLength;
        if (!outputFrame) outputFrame = requestAnimationFrame(flushOutput);
      }
    }
    return;
  }
  outputQueue.push(data);
  outputPendingBytes += data.byteLength;
  if (!outputFrame) outputFrame = requestAnimationFrame(flushOutput);
}

function flushOutput(): void {
  outputFrame = 0;
  if (!outputQueue.length) return;
  const chunks = outputQueue.splice(0);
  const size = chunks.reduce((n, chunk) => n + chunk.byteLength, 0);
  const data = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) { data.set(chunk, offset); offset += chunk.byteLength; }
  term.write(data, () => {
    outputPendingBytes = Math.max(0, outputPendingBytes - size);
    if (outputPendingBytes < OUTPUT_MAX / 2) outputSkipped = false;
    resolveOutputDrain();
  });
}

/** Flushes queued and in-flight writes and resolves after xterm parsed them. */
function waitForOutputDrain(): Promise<void> {
  if (outputFrame) cancelAnimationFrame(outputFrame);
  outputFrame = 0;
  flushOutput();
  if (outputPendingBytes === 0) return Promise.resolve();
  return new Promise((resolve) => outputDrainWaiters.push(resolve));
}

// --- links ------------------------------------------------------------------------
// Every tapped link (plain URLs and OSC 8 hyperlinks) goes through openLink:
// http(s) only, opened by native in an in-app Safari sheet (VMController,
// LinkPolicy re-checks it). In a desktop browser, a new tab.

function openLink(uri: string): void {
  let url: URL;
  try {
    url = new URL(uri);
  } catch {
    return;
  }
  if (url.protocol !== "http:" && url.protocol !== "https:") return;
  if (window.webkit?.messageHandlers?.uk) {
    post({ type: "openURL", url: uri });
  } else {
    window.open(uri, "_blank", "noopener");
  }
}

// OSC 8: replaces xterm's default handler, which asks with confirm() (no UI in our web view).
term.options.linkHandler = { activate: (_e, uri) => openLink(uri), allowNonHttpProtocols: false };

/** One buffer row as links.ts reads it: a character per cell, non-ASCII as a space. */
let scratchCell: IBufferCell | undefined;
function rowAt(index: number): Row | null {
  const buffer = term.buffer.active;
  const line = buffer.getLine(index);
  if (!line) return null;
  let text = "";
  for (let x = 0; x < term.cols; x++) {
    scratchCell = line.getCell(x, scratchCell);
    const ch = scratchCell?.getChars() ?? "";
    text += ch.length === 1 && ch >= "!" && ch <= "~" ? ch : " ";
  }
  return { text, wrapped: line.isWrapped };
}

// URLs broken by real newlines (links.ts). Registered before the addon, so
// where both match (the addon sees only the first piece) this full link wins:
// xterm uses the earliest provider with a link at the tapped cell.
term.registerLinkProvider({
  provideLinks(y, callback) {
    const index = y - 1;
    const here = rowAt(index);
    if (!here) return callback(undefined);
    // Walk out to the rows a joined URL through this row could span.
    const reach = MAX_JOINED_ROWS;
    const rows: Row[] = [here];
    let first = index;
    while (first > 0 && index - first < reach) {
      const prev = rowAt(first - 1);
      if (!prev || !(rows[0]!.wrapped || continuesHard(prev.text, rows[0]!.text, term.cols))) break;
      rows.unshift(prev);
      first--;
    }
    while (rows.length < 2 * reach) {
      const next = rowAt(first + rows.length);
      if (!next || !(next.wrapped || continuesHard(rows[rows.length - 1]!.text, next.text, term.cols))) break;
      rows.push(next);
    }
    if (rows.length < 2) return callback(undefined);
    const links: ILink[] = findHardWrappedLinks(rows, term.cols)
      .filter((l) => first + l.start.row <= index && index <= first + l.end.row)
      .map((l) => ({
        text: l.url,
        range: { start: { x: l.start.col + 1, y: first + l.start.row + 1 }, end: { x: l.end.col + 1, y: first + l.end.row + 1 } },
        activate: (_e, text) => openLink(text),
      }));
    callback(links.length ? links : undefined);
  },
});

// URLs within one line, including rows the terminal soft-wrapped.
term.loadAddon(new WebLinksAddon((_e, uri) => openLink(uri)));

// iOS: no autocorrect, autocapitalisation or smart punctuation in the terminal's input.
const textarea = host.querySelector("textarea");
if (textarea) {
  for (const [k, v] of Object.entries({ autocapitalize: "off", autocorrect: "off", autocomplete: "off", spellcheck: "false", enterkeyhint: "send" })) {
    textarea.setAttribute(k, v);
  }
}

// Touch selection (long press, drag) for xterm, which only selects with a mouse.
const touchSelection = attachTouchSelection(term, host, post);

// A paste WebKit performs itself (⌘V, the keyboard's or edit menu's Paste)
// takes the same path as every other paste: UK.paste -> sanitizePaste ->
// term.paste. Capture phase on the host, so xterm's own paste listeners (on
// its textarea and element) never see it and nothing is pasted twice.
host.addEventListener("paste", (e) => {
  e.preventDefault();
  e.stopImmediatePropagation();
  const text = e.clipboardData?.getData("text/plain") ?? "";
  if (text) api.paste(text);
}, { capture: true });

let vm: KernelInstance | null = null;
let ctrl = false;
let bootPhase: BootPhase = "compile";
let kernelStartedAt = 0;
let guestReadyAt = 0;
let guestReadySent = false;
const userActivity = new UserActivityGate();
const readyDetector = new GuestReadyDetector(config.distro);
let readyFallback: ReturnType<typeof setTimeout> | undefined;
/** DEBUG terminal-only mode (no kernel): typed input echoes locally. */
let localEcho = false;

function setBootPhase(phase: BootPhase): void {
  const order: BootPhase[] = ["compile", "memory", "start", "kernel", "userland", "ready"];
  if (order.indexOf(phase) < order.indexOf(bootPhase)) return;
  bootPhase = phase;
  post({ type: "bootPhase", phase });
}

function markGuestReady(reason: "prompt" | "timeout"): void {
  if (guestReadySent) return;
  guestReadySent = true;
  guestReadyAt = performance.now();
  userActivity.ready(guestReadyAt);
  clearTimeout(readyFallback);
  setBootPhase("ready");
  post({ type: "guestReady", reason, ms: Math.round(guestReadyAt - kernelStartedAt) });
}


function reportUserActivity(): void {
  if (guestReadySent && userActivity.shouldReport(performance.now())) post({ type: "userActivity" });
}

function setCtrl(on: boolean, notify = true): void {
  if (ctrl === on) return;
  ctrl = on;
  if (notify) post({ type: "ctrl", on });
}

/** Ctrl applied to one typed character: a-z and @[\]^_ map to 0x00-0x1f, ? to DEL. */
export function ctrlChar(ch: string): string {
  if (ch.length !== 1) return ch;
  const c = ch.toUpperCase().charCodeAt(0);
  if (c >= 0x40 && c <= 0x5f) return String.fromCharCode(c - 0x40);
  if (ch === " ") return "\x00";
  if (ch === "?") return "\x7f";
  return ch;
}

function send(data: string | Uint8Array): void {
  if (vm) {
    vm.write(data);
  } else if (localEcho && typeof data === "string") {
    queueOutput(data.replace(/\r/g, "\r\n").replace(/\x7f/g, "\b \b"));
  }
}

// onData can include xterm's automatic terminal replies. onKey is a real DOM
// key gesture; paste and accessory-bar input report through their explicit APIs.
term.onKey(() => reportUserActivity());

term.onData((data) => {
  if (ctrl && data.length === 1) {
    setCtrl(false);
    send(ctrlChar(data));
    return;
  }
  send(data);
});
term.onBinary((data) => {
  const bytes = new Uint8Array(data.length);
  for (let i = 0; i < data.length; i++) bytes[i] = data.charCodeAt(i) & 0xff;
  send(bytes);
});

let lastSize = { cols: term.cols, rows: term.rows };
/**
 * Fits the terminal to its host and tells the guest. Guarded: a host with no
 * size (mid-rotation, hidden) or a fit that yields nonsense is skipped.
 */
function refit(): void {
  if (host.clientWidth < 1 || host.clientHeight < 1) return;
  const dims = fit.proposeDimensions();
  const size = sanitizeSize(dims?.cols, dims?.rows);
  if (!size) return;
  if (size.cols !== term.cols || size.rows !== term.rows) {
    try {
      term.resize(size.cols, size.rows);
    } catch {
      return;
    }
  }
  term.options.scrollback = Math.max(0, Math.min(1000, Math.floor(4_000_000 / Math.max(1, size.cols * 12))));
  if (size.cols !== lastSize.cols || size.rows !== lastSize.rows) {
    lastSize = size;
    vm?.resize(size.cols, size.rows);
  }
}
// One refit per layout settle: rotation fires many resize callbacks.
let refitTimer: ReturnType<typeof setTimeout> | undefined;
function scheduleRefit(delay = 60): void {
  clearTimeout(refitTimer);
  refitTimer = setTimeout(() => requestAnimationFrame(refit), delay);
}
new ResizeObserver(() => scheduleRefit()).observe(host);
refit();

// --- bridge (native -> page) -------------------------------------------------------

const KEYS: Record<string, [string, string?]> = {
  // [normal, application-cursor mode]
  esc: ["\x1b"],
  tab: ["\t"],
  up: ["\x1b[A", "\x1bOA"],
  down: ["\x1b[B", "\x1bOB"],
  right: ["\x1b[C", "\x1bOC"],
  left: ["\x1b[D", "\x1bOD"],
  home: ["\x1b[H", "\x1bOH"],
  end: ["\x1b[F", "\x1bOF"],
  pgup: ["\x1b[5~"],
  pgdn: ["\x1b[6~"],
};

const api = {
  /** Text from the accessory bar (|, ~, / ...): goes through the sticky Ctrl like typed text. */
  input(text: string): void {
    reportUserActivity();
    if (ctrl && text.length === 1) {
      setCtrl(false);
      send(ctrlChar(text));
    } else {
      send(text);
    }
  },
  key(name: string): void {
    const k = KEYS[name];
    if (!k) return;
    reportUserActivity();
    const app = term.modes.applicationCursorKeysMode;
    setCtrl(false);
    send(app && k[1] ? k[1] : k[0]);
  },
  setCtrl(on: boolean): void {
    setCtrl(on, false);
    term.focus();
  },
  /** The only way pasted text reaches the guest (bracketed when the guest turned it on). */
  paste(text: string): void {
    reportUserActivity();
    setCtrl(false);
    term.paste(sanitizePaste(text));
    term.focus();
  },
  selection(): string {
    return term.getSelection();
  },
  screenText(): string {
    const b = term.buffer.active;
    const lines: string[] = [];
    for (let y = 0; y < term.rows; y++) lines.push(b.getLine(b.viewportY + y)?.translateToString(true) ?? "");
    return lines.join("\n").replace(/\s+$/, "") + "\n";
  },
  selectAll(): void {
    term.selectAll();
  },
  /** The keyboard bar's Select toggle: one-finger drags select instead of scrolling. */
  setSelectMode(on: boolean): void {
    touchSelection.setSelectMode(on);
  },
  /** Clears the selection and leaves selection mode (after a copy). */
  clearSelection(): void {
    touchSelection.clear();
  },
  setFontSize(px: number): void {
    if (!Number.isFinite(px) || px < 6 || px > 48) return;
    term.options.fontSize = px;
    scheduleRefit(0);
  },
  /** The terminal's recent contents (for restoring them after iOS stops the machine). */
  snapshot(): string {
    return snapshotScreen(true);
  },
  /** Native calls this immediately before backgrounding. */
  backgroundHeartbeat(): void {
    sendHeartbeat();
  },
  /** Stops the machine and drops everything before the page is replaced (Restart). */
  async shutdown(): Promise<boolean> {
    stopTimers();
    const saved = await this.sync();
    if (vm) {
      try { vm.stop(); } catch { /* already stopped */ }
      vm = null;
    }
    net?.close?.();
    clearOutputQueue();
    debugMemory = null;
    debugModule = null;
    return saved;
  },
  /** Native calls this once a size change (rotation, keyboard) has settled. */
  refit(): void {
    scheduleRefit(0);
  },
  netStats(): Record<string, number> | null {
    return net ? { ...net.counters } : null;
  },
  focus(): void {
    term.focus();
  },
  blur(): void {
    term.blur();
  },
  /** Flush the data disk before the app reloads the page (Reboot) or goes to the background. */
  async sync(): Promise<boolean> {
    if (!vm) return true;
    try {
      await Promise.race([vm.sync(), new Promise((_, rej) => setTimeout(() => rej(new Error("timeout")), 4000))]);
      return true;
    } catch (e) {
      log(`[host] sync: ${(e as Error).message}`);
      return false;
    }
  },
  stats(): Record<string, unknown> {
    if (!vm) return {};
    try {
      const s = vm.stats() as unknown as Record<string, unknown>;
      return JSON.parse(JSON.stringify(s, (_k, v) => (typeof v === "bigint" ? Number(v) : v)));
    } catch {
      return {};
    }
  },
};
window.UK = api;

// --- environment report -------------------------------------------------------------

async function probeWorker(): Promise<string> {
  if (typeof Worker !== "function") return "no Worker";
  try {
    const url = URL.createObjectURL(new Blob(["postMessage(typeof SharedArrayBuffer)"], { type: "text/javascript" }));
    const w = new Worker(url);
    const r = await Promise.race([
      new Promise<string>((res) => (w.onmessage = (e) => res(`ok (SAB in worker: ${e.data})`))),
      new Promise<string>((res) => (w.onerror = (e) => res(`error: ${e.message || "failed"}`))),
      new Promise<string>((res) => setTimeout(() => res("timeout"), 2000)),
    ]);
    w.terminate();
    URL.revokeObjectURL(url);
    return r;
  } catch (e) {
    return `threw: ${(e as Error).message}`;
  }
}

async function probeIdb(): Promise<string> {
  if (typeof indexedDB === "undefined") return "unavailable";
  return new Promise((res) => {
    try {
      const req = indexedDB.open("uk-probe", 1);
      req.onsuccess = () => { req.result.close(); res("ok"); };
      req.onerror = () => res(`error: ${req.error?.message}`);
      setTimeout(() => res("timeout"), 2000);
    } catch (e) {
      res(`threw: ${(e as Error).message}`);
    }
  });
}

async function probeRange(): Promise<string> {
  try {
    const r = await fetch(`${config.distro}.erofs`, { headers: { Range: "bytes=1024-1031" } });
    const n = (await r.arrayBuffer()).byteLength;
    return `${r.status} ${r.headers.get("content-range") ?? "(no content-range)"} ${n} bytes`;
  } catch (e) {
    return `threw: ${(e as Error).message}`;
  }
}

async function environment(): Promise<Record<string, unknown>> {
  const g = globalThis as unknown as Record<string, unknown>;
  const wasm = typeof WebAssembly === "object" ? (WebAssembly as unknown as Record<string, unknown>) : {};
  let storage: unknown = null;
  try {
    const est = await navigator.storage?.estimate?.();
    storage = est ? { quotaMiB: Math.round((est.quota ?? 0) / 1048576), usageMiB: Math.round((est.usage ?? 0) / 1048576) } : null;
  } catch { /* none */ }
  let persisted: boolean | null = null;
  try { persisted = (await navigator.storage?.persist?.()) ?? null; } catch { /* none */ }
  return {
    href: location.href,
    userAgent: navigator.userAgent,
    isSecureContext: g.isSecureContext,
    crossOriginIsolated: g.crossOriginIsolated,
    SharedArrayBuffer: typeof SharedArrayBuffer,
    AtomicsWaitAsync: typeof (Atomics as unknown as Record<string, unknown>).waitAsync,
    WebAssemblySuspending: typeof wasm.Suspending,
    WebAssemblyPromising: typeof wasm.promising,
    compileStreaming: typeof wasm.compileStreaming,
    worker: await probeWorker(),
    indexedDB: await probeIdb(),
    opfs: typeof navigator.storage?.getDirectory,
    range: await probeRange(),
    storage,
    persisted,
    deviceMemory: (navigator as unknown as Record<string, unknown>).deviceMemory ?? null,
    // What the SDK would pick on its own (the app overrides it; see MemoryPolicy.swift).
    sdkAutoMemory: autoMemoryMiB(),
    sdkIsMobile: isMobile(),
    pointerCoarse: matchMedia("(pointer: coarse)").matches,
    pointerFine: matchMedia("(pointer: fine)").matches,
    anyPointerFine: matchMedia("(any-pointer: fine)").matches,
    memoryRequestedMiB: config.memoryMiB,
    hardwareConcurrency: navigator.hardwareConcurrency,
  };
}

// --- keeping state through a jetsam ------------------------------------------------------
// iOS may kill the web content process for memory at any moment; native then
// restarts it. The data disk is flushed every 20 s so little is lost (the
// guest's ext4 journal covers the rest), and a bounded terminal snapshot goes
// to native only after output has been quiet and no more than once per 10 s.

const SNAPSHOT_MS = 1000;
const SNAPSHOT_MIN_INTERVAL_MS = 10000;
const SYNC_MS = 20000;
const SNAPSHOT_MAX = 256 * 1024;
const HEARTBEAT_MS = 5000;
const MEMINFO_MS = 30000;
let screenDirty = false;
let snapshotTimer: ReturnType<typeof setInterval> | undefined;
let syncTimer: ReturnType<typeof setInterval> | undefined;
let heartbeatTimer: ReturnType<typeof setInterval> | undefined;
let meminfoTimer: ReturnType<typeof setInterval> | undefined;
let debugMemory: WebAssembly.Memory | null = null;
let snapshotBytes = 0;
let lastSnapshotAt = 0;
let lastSnapshotData = "";
let guestTouchedHighWater = 0;
term.onWriteParsed(() => { screenDirty = true; lastOutputAt = performance.now(); });

function snapshotScreen(force = false): string {
  const now = performance.now();
  if (!force && (!screenDirty || now - lastOutputAt < 1000 || now - lastSnapshotAt < SNAPSHOT_MIN_INTERVAL_MS)) {
    return lastSnapshotData;
  }
  for (const rows of [300, 100, 0]) {
    const data = serializer.serialize({ scrollback: rows });
    if (new Blob([data]).size <= SNAPSHOT_MAX) {
      snapshotBytes = new Blob([data]).size;
      lastSnapshotAt = now;
      screenDirty = false;
      lastSnapshotData = data;
      return lastSnapshotData;
    }
  }
  snapshotBytes = 0;
  lastSnapshotAt = now;
  screenDirty = false;
  lastSnapshotData = "";
  return lastSnapshotData;
}

function imageCacheStats(): { chunks: number; bytes: number } {
  try {
    const disk = (vm as unknown as { kernel?: { block?: { disks?: Array<{ base?: { chunks?: Map<unknown, Uint8Array> } }> } } })?.kernel?.block?.disks?.[0];
    const chunks = disk?.base?.chunks;
    if (!chunks) return { chunks: 0, bytes: 0 };
    let bytes = 0;
    for (const chunk of chunks.values()) bytes += chunk.byteLength;
    return { chunks: chunks.size, bytes };
  } catch { return { chunks: 0, bytes: 0 }; }
}

function sendHeartbeat(): void {
  const stats = vm?.stats();
  const cache = imageCacheStats();
  const perf = (performance as unknown as { memory?: { usedJSHeapSize: number; totalJSHeapSize: number } }).memory ?? null;
  post(heartbeatPayload({
    wasmBytes: vm ? vm.memoryMiB * 1048576 : debugMemory?.buffer.byteLength ?? 0,
    guestTouchedBytes: guestTouchedHighWater,
    jit: stats?.jit,
    imageChunks: cache.chunks,
    imageCacheBytes: cache.bytes,
    xtermPendingBytes: outputPendingBytes,
    scrollbackRows: term.buffer.active.length,
    snapshotBytes,
    performanceMemory: perf,
    phase: bootPhase,
  }));
}

async function readGuestMemory(): Promise<void> {
  if (!vm || !guestReadySent) return;
  try {
    const result = await vm.exec("/bin/cat", ["/proc/meminfo"], { encoding: "utf8", maxBuffer: 64 * 1024 });
    const info = parseMeminfo(result.stdout);
    if (info) guestTouchedHighWater = Math.max(guestTouchedHighWater, info.totalBytes - info.freeBytes);
  } catch { /* stats are optional; never disturb the guest for diagnostics */ }
}

function startTimers(): void {
  stopTimers();
  snapshotTimer = setInterval(() => {
    const now = performance.now();
    if (!screenDirty || now - lastOutputAt < 1000 || now - lastSnapshotAt < SNAPSHOT_MIN_INTERVAL_MS) return;
    const data = snapshotScreen();
    if (data) post({ type: "screen", data });
  }, SNAPSHOT_MS);
  syncTimer = setInterval(() => {
    vm?.sync().catch((e: unknown) => log(`[host] periodic sync: ${(e as Error)?.message ?? e}`));
  }, SYNC_MS);
  heartbeatTimer = setInterval(sendHeartbeat, HEARTBEAT_MS);
  meminfoTimer = setInterval(() => void readGuestMemory(), MEMINFO_MS);
  sendHeartbeat();
}

function stopTimers(): void {
  clearInterval(snapshotTimer);
  clearInterval(syncTimer);
  clearInterval(heartbeatTimer);
  clearInterval(meminfoTimer);
  clearTimeout(readyFallback);
}

function restoreEarlierScreen(): void {
  const screen = config.restoreScreen;
  const note = config.restoreNote;
  config.restoreScreen = null;
  config.restoreNote = null;
  window.UK_CONFIG = undefined;
  if (!screen) return;
  queueOutput(screen);
  queueOutput(`\r\n\x1b[0m${DIM}${note ?? "— machine restarted —"}${OFF}\r\n\r\n`);
}

/** DEBUG leak probe: hold N MiB of touched wasm memory, like a guest's RAM. */
function debugAllocate(mib: number): void {
  if (!(mib > 0)) return;
  const pages = Math.ceil((mib * 1048576) / 65536);
  debugMemory = new WebAssembly.Memory({ initial: pages, maximum: pages });
  const bytes = new Uint8Array(debugMemory.buffer);
  for (let i = 0; i < bytes.length; i += 4096) bytes[i] = 1;
  term.write(`[debug] holding ${mib} MiB of touched WebAssembly memory\r\n$ `);
}

let debugModule: WebAssembly.Module | null = null;
/** DEBUG: compile (not run) the kernel, keeping the module, to measure what compiling costs. */
async function debugCompile(): Promise<void> {
  const t0 = performance.now();
  try {
    debugModule = await WebAssembly.compileStreaming(fetch("unkernel.wasm"));
    term.write(`[debug] compiled unkernel.wasm in ${Math.round(performance.now() - t0)} ms\r\n$ `);
  } catch (e) {
    term.write(`[debug] compile failed: ${(e as Error).message}\r\n$ `);
  }
}

const sleepFrame = () => new Promise<void>((resolve) => requestAnimationFrame(() => resolve()));

type ProbeResult = { pass: "idle" | "flooded"; reachedMiB: number; survived: boolean };

async function probePass(pass: "idle" | "flooded"): Promise<ProbeResult> {
  post({ type: "probeProgress", pass, reachedMiB: 0 });
  if (pass === "flooded") {
    const chunk = new Uint8Array(64 * 1024).fill(88);
    chunk[chunk.length - 1] = 10;
    for (let sent = 0; sent < 20 * 1048576; sent += chunk.length) {
      if (outputPendingBytes + chunk.length > OUTPUT_MAX) await waitForOutputDrain();
      queueOutput(chunk);
    }
    await waitForOutputDrain();
  }

  let allocated = 0;
  for (const mib of [2048, 1536, 1024]) {
    try {
      const pages = Math.ceil((mib * 1048576) / 65536);
      debugMemory = new WebAssembly.Memory({ initial: pages, maximum: pages });
      allocated = mib;
      break;
    } catch { /* try the next address-space size */ }
  }
  if (!debugMemory) {
    return { pass, reachedMiB: 0, survived: false };
  }

  const bytes = new Uint8Array(debugMemory.buffer);
  let reached = 0;
  post({ type: "probeProgress", pass, reachedMiB: reached });
  for (let endMiB = 64; endMiB <= allocated; endMiB += 64) {
    // Native synchronously persists the last completed boundary before the next writes.
    post({ type: "probeProgress", pass, reachedMiB: reached });
    const start = reached * 1048576;
    const end = Math.min(endMiB * 1048576, bytes.length);
    for (let i = start; i < end; i += 16 * 1024) bytes[i] = 1;
    reached = Math.round(end / 1048576);
    post({ type: "probeProgress", pass, reachedMiB: reached });
    sendHeartbeat();
    await sleepFrame();
  }
  debugMemory = null;
  return { pass, reachedMiB: reached, survived: true };
}

async function runMemoryProbe(pass: "idle" | "flooded"): Promise<void> {
  setBootPhase("compile");
  let finished = false;
  try {
    debugModule = await WebAssembly.compileStreaming(fetch("unkernel.wasm"));
    startTimers();
    const result = await probePass(pass);
    post({ type: "probeFinished", ...result });
    finished = true;
    queueOutput("\r\n[memory probe finished]\r\n$ ");
    await waitForOutputDrain();
  } catch {
    if (!finished) post({ type: "probeFinished", pass, reachedMiB: 0, survived: false });
  } finally {
    stopTimers();
    sendHeartbeat();
    post({ type: "probeEnded" });
  }
}

// --- DEBUG network self-test (forced terminal mode only) ----------------------------------

/** Exercises the native bridge without a kernel: lookup, connect, write, half-close, data, close. */
async function netSelfTest(backend: NonNullable<typeof net>): Promise<void> {
  const host = "example.com";
  try {
    const addrs = await backend.lookup(host);
    term.write(`[debug] net: ${host} -> ${addrs.join(", ")}\r\n`);
    const chunks: Uint8Array[] = [];
    const result = await new Promise<string>((resolve) => {
      const conn = backend.connect({ host: addrs[0]!, port: 80 }, {
        onConnect() {
          conn.write(new TextEncoder().encode(`HEAD / HTTP/1.1\r\nHost: ${host}\r\nConnection: close\r\n\r\n`));
        },
        onData(d) { chunks.push(d); },
        // The server half-closed after its reply: close our side too (exercises end()).
        onEnd() { conn.end(); },
        onDrain() {},
        onClose(err) { resolve(err ? `error ${err.message}` : "closed cleanly"); },
      });
      setTimeout(() => resolve("timeout"), 15000);
    });
    const text = new TextDecoder().decode(chunks.length ? chunks.reduce((a, b) => { const c = new Uint8Array(a.length + b.length); c.set(a); c.set(b, a.length); return c; }) : new Uint8Array());
    const first = text.split("\r\n")[0] || "(no data)";
    term.write(`[debug] net: tcp ${addrs[0]}:80 ${first} (${text.length} bytes, ${result})\r\n$ `);
    try { await backend.lookup("does-not-exist.invalid"); } catch (e) {
      term.write(`\r\n[debug] net: NXDOMAIN -> ${(e as { code?: string }).code}\r\n$ `);
    }
    post({ type: "log", line: `[debug] net self-test: ${first}; ${result}` });
  } catch (e) {
    term.write(`[debug] net self-test failed: ${(e as Error).message}\r\n$ `);
  }
}

// --- boot ------------------------------------------------------------------------------

const net = config.network ? nativeBackend(post) : null;

const DIM = "\x1b[2m", OFF = "\x1b[0m";

function stage(name: string, detail?: string, progress?: number): void {
  post({ type: "stage", stage: name, detail: detail ?? null, progress: progress ?? null });
}

function onProgress(p: BootProgress): void {
  switch (p.stage) {
    case "download":
      stage("download", `Loading the ${p.what}`, p.total ? p.loaded / p.total : undefined);
      break;
    case "compile":
      setBootPhase("compile");
      stage("compile", "Compiling the kernel");
      break;
    case "compiled":
      log(`[host] compiled in ${p.ms} ms (memory64: ${p.memory64})`);
      break;
    case "memory": {
      setBootPhase("memory");
      const m = p as unknown as { mib?: number; requestedMiB?: number; failures?: string[] };
      post({ type: "memory", mib: m.mib ?? null, requestedMiB: m.requestedMiB ?? null, failures: m.failures ?? [] });
      stage("memory", `Allocating ${m.mib ?? "?"} MiB of memory`);
      break;
    }
    case "instantiate":
      stage("instantiate", "Starting the kernel");
      break;
    case "start":
      setBootPhase("start");
      stage("start", "Booting Linux");
      break;
    default:
      break;
  }
}

async function boot(): Promise<void> {
  restoreEarlierScreen();
  stage("check", "Checking WebAssembly support");
  const env = await environment();
  post({ type: "environment", env });

  const support = await checkSupport();
  post({ type: "support", ok: support.ok, problems: support.problems, jspi: support.jspi, memory64: support.memory64, forced: !support.ok && config.forceTerminal });
  if (!support.ok) {
    if (config.memoryProbe) {
      post({ type: "probeFinished", pass: config.memoryProbePass, reachedMiB: 0, survived: false });
      post({ type: "probeEnded" });
      return;
    }
    if (config.forceTerminal) {
      // DEBUG only: exercise the terminal, keyboard bar and rotation without a kernel.
      localEcho = true;
      term.write(`\x1b[33m[debug] no JSPI here (${support.problems.join("; ")}).\x1b[0m\r\n`);
      term.write("[debug] terminal-only mode: keys echo locally, no kernel runs.\r\n$ ");
      post({ type: "running", ms: 0, stats: {}, forced: true, distro: config.distro });
      kernelStartedAt = performance.now();
      setBootPhase("kernel");
      markGuestReady("prompt");
      term.focus();
      debugAllocate(config.debugAllocMiB);
      if (config.debugCompileKernel) void debugCompile();
      startTimers();
      if (net) void netSelfTest(net);
    }
    return;
  }

  if (config.memoryProbe) {
    await runMemoryProbe(config.memoryProbePass);
    return;
  }

  const t0 = performance.now();
  try {
    const distro = await openDistroDisk(new URL(`${config.distro}.erofs`, location.href), { prefetch: false, log });
    vm = await createKernel({
      // Both served by the app from its bundle (App/Web/).
      kernel: new URL("unkernel.wasm", location.href).href,
      distro,
      // Real TCP + DNS through the app's sockets (nativenet.ts), or no eth0 at all.
      ...(net ? { net } : {}),
      // The persistent /data disk, in IndexedDB (the SDK falls back to memory if it cannot open it).
      disks: config.persist ? [{ kind: "data", template: "bundled" }] : [],
      // One CPU on this thread: SMP needs a worker plus cross-origin isolation, and worker mode is experimental.
      cpus: 1,
      // Always set by the app (MemoryPolicy.swift); the SDK's own guess is wrong in WKWebView.
      ...(config.memoryMiB > 0 ? { memoryMiB: config.memoryMiB } : {}),
      memoryFallbackMiB: config.memoryFallbackMiB,
      ...(config.zram ? { zram: true } : {}),
      jit: config.jit,
      consoleSize: { cols: term.cols, rows: term.rows },
      onProgress,
      log: (line: string) => log(line),
      onDiskError: (index, error) => post({ type: "diskError", index, message: String((error as Error)?.message ?? error) }),
    });
  } catch (e) {
    const err = e as Error;
    const kind = e instanceof BootError ? ` (${(e as BootError & { stage?: string }).stage ?? "boot"})` : "";
    post({ type: "error", message: `${err.message}${kind}` });
    term.write(`\r\n\x1b[31mBoot failed: ${err.message}${OFF}\r\n`);
    return;
  }

  kernelStartedAt = performance.now();
  setBootPhase("kernel");
  vm.onOutput((bytes) => {
    const text = cleanConsole(new TextDecoder().decode(bytes));
    if (/\/init|OpenRC|Welcome to|login:/i.test(text)) setBootPhase("userland");
    if (!guestReadySent && readyDetector.push(bytes)) markGuestReady("prompt");
    queueOutput(bytes);
  });
  refit();
  const stats = api.stats();
  startTimers();
  post({ type: "running", ms: Math.round(performance.now() - t0), stats, distro: config.distro, image: (vm as unknown as { distro?: { image?: string; name?: string } }).distro ?? null, network: !!net });
  readyFallback = setTimeout(() => markGuestReady("timeout"), 120000);
  term.focus();

  const result = await vm.exited;
  const r = result as unknown as { code?: number; kind?: string; reason?: string };
  queueOutput(`\r\n${DIM}[machine ${r.kind ?? "stopped"}${r.code !== undefined ? `, code ${r.code}` : ""}]${OFF}\r\n`);
  await waitForOutputDrain();
  stopTimers();
  post({ type: "exited", code: r.code ?? null, kind: r.kind ?? null, reason: r.reason ?? null });
  vm = null;
  clearOutputQueue();
  net?.close?.();
}

window.addEventListener("error", (e) => post({ type: "log", line: `[page] error: ${e.message}` }));
window.addEventListener("unhandledrejection", (e) => post({ type: "log", line: `[page] unhandled: ${String((e.reason as Error)?.message ?? e.reason)}` }));
document.addEventListener("visibilitychange", () => { if (document.visibilityState === "hidden") sendHeartbeat(); });
window.addEventListener("pagehide", sendHeartbeat);

post({ type: "loaded" });
void boot();

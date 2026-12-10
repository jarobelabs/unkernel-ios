// SPDX-License-Identifier: GPL-2.0-or-later
// A NetBackend for the unkernel SDK whose TCP connections and DNS lookups are
// carried by the iOS app (Network.framework, App/Sources/Web/NativeNetwork.swift)
// instead of a Wisp proxy: real sockets from the device, real addresses, real
// half-close, and no third-party relay.
//
//   page -> native: webkit.messageHandlers.uk.postMessage({ type: "net", op, ... })
//     connect {id, host, port} | write {id, data(base64), n} | end {id} | close {id}
//     pause {id} | resume {id} | lookup {req, name}
//   native -> page: window.UKNet.event(id, kind, payload)
//     kind: "connect" | "data" (base64) | "end" | "sent" (bytes) | "close" (error message or null)
//   native -> page: window.UKNet.resolved(req, addresses | null, errorCode | null)
import type { NetBackend, NetConnection, NetConnectionEvents } from "unkernel/web";

/** Largest write per bridge message (base64 makes it ~64 KiB on the wire). */
export const MAX_WRITE_CHUNK = 48 * 1024;

type Post = (message: Record<string, unknown>) => void;

export function toBase64(bytes: Uint8Array): string {
  const native = (bytes as unknown as { toBase64?: () => string }).toBase64;
  if (typeof native === "function") return native.call(bytes);
  let s = "";
  for (let i = 0; i < bytes.length; i += 0x8000) {
    s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000) as unknown as number[]);
  }
  return btoa(s);
}

export function fromBase64(text: string): Uint8Array {
  const native = (Uint8Array as unknown as { fromBase64?: (s: string) => Uint8Array }).fromBase64;
  if (typeof native === "function") return native(text);
  const s = atob(text);
  const out = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
  return out;
}

export type NetCounters = { opened: number; active: number; bytesIn: number; bytesOut: number; lookups: number };

class NativeConnection implements NetConnection {
  buffered = 0;
  closed = false;

  constructor(
    readonly id: number,
    readonly ev: NetConnectionEvents,
    private readonly post: Post,
    private readonly counters: NetCounters,
    private readonly forget: (id: number) => void,
  ) {}

  write(data: Uint8Array): void {
    if (this.closed || data.length === 0) return;
    for (let off = 0; off < data.length; off += MAX_WRITE_CHUNK) {
      const chunk = data.subarray(off, Math.min(off + MAX_WRITE_CHUNK, data.length));
      this.buffered += chunk.length;
      this.counters.bytesOut += chunk.length;
      this.post({ type: "net", op: "write", id: this.id, data: toBase64(chunk), n: chunk.length });
    }
  }

  end(): void {
    if (!this.closed) this.post({ type: "net", op: "end", id: this.id });
  }

  destroy(): void {
    if (this.closed) return;
    this.closed = true;
    this.post({ type: "net", op: "close", id: this.id });
    this.forget(this.id);
  }

  pause(): void {
    if (!this.closed) this.post({ type: "net", op: "pause", id: this.id });
  }

  resume(): void {
    if (!this.closed) this.post({ type: "net", op: "resume", id: this.id });
  }

  /** An event from native; returns false once the connection is finished. */
  event(kind: string, payload: unknown): void {
    if (this.closed) return;
    switch (kind) {
      case "connect":
        this.ev.onConnect();
        break;
      case "data": {
        const bytes = fromBase64(String(payload ?? ""));
        this.counters.bytesIn += bytes.length;
        this.ev.onData(bytes);
        break;
      }
      case "end":
        this.ev.onEnd();
        break;
      case "sent":
        this.buffered = Math.max(0, this.buffered - (Number(payload) || 0));
        this.ev.onDrain();
        break;
      case "close": {
        this.closed = true;
        this.forget(this.id);
        const message = typeof payload === "string" && payload ? payload : null;
        this.ev.onClose(message ? Object.assign(new Error(message), { code: message.split(":")[0] }) : null);
        break;
      }
      default:
        break;
    }
  }
}

/**
 * The backend. `post` sends to native; the returned object also installs
 * window.UKNet for native's replies.
 */
export function nativeBackend(post: Post): NetBackend & { counters: NetCounters } {
  const conns = new Map<number, NativeConnection>();
  const lookups = new Map<number, { resolve: (a: string[]) => void; reject: (e: unknown) => void }>();
  const counters: NetCounters = { opened: 0, active: 0, bytesIn: 0, bytesOut: 0, lookups: 0 };
  let nextId = 1;
  let nextReq = 1;
  const forget = (id: number) => {
    if (conns.delete(id)) counters.active = conns.size;
  };

  (window as unknown as { UKNet: unknown }).UKNet = {
    event(id: number, kind: string, payload: unknown): void {
      conns.get(id)?.event(kind, payload);
    },
    resolved(req: number, addresses: string[] | null, code: string | null): void {
      const p = lookups.get(req);
      if (!p) return;
      lookups.delete(req);
      if (addresses && addresses.length) p.resolve(addresses);
      else p.reject(Object.assign(new Error(code ?? "ENOTFOUND"), { code: code ?? "ENOTFOUND" }));
    },
    counters: () => ({ ...counters }),
  };

  return {
    counters,
    connect(addr, ev) {
      const id = nextId++;
      const conn = new NativeConnection(id, ev, post, counters, forget);
      conns.set(id, conn);
      counters.opened++;
      counters.active = conns.size;
      post({ type: "net", op: "connect", id, host: addr.host, port: addr.port });
      return conn;
    },
    lookup(name) {
      const req = nextReq++;
      counters.lookups++;
      return new Promise<string[]>((resolve, reject) => {
        lookups.set(req, { resolve, reject });
        post({ type: "net", op: "lookup", req, name });
      });
    },
    close() {
      for (const conn of [...conns.values()]) conn.destroy();
      for (const p of lookups.values()) p.reject(Object.assign(new Error("closed"), { code: "ECONNABORTED" }));
      lookups.clear();
    },
  };
}

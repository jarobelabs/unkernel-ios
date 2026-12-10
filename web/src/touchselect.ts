// SPDX-License-Identifier: GPL-2.0-or-later
// Touch text selection for the terminal. xterm.js selects with a mouse only,
// so on a phone this module adds it, entirely in the page (no native gesture
// recognizers; see README, "Rotation crash"):
//
// - long press (LONG_PRESS_MS, under MOVE_SLOP px of movement) selects the
//   word under the finger and enters selection mode;
// - in selection mode a one-finger drag extends the selection from its anchor,
//   scrolling the viewport when the finger is in the top or bottom row;
// - lifting the finger asks native for the edit menu at that point;
// - a tap clears the selection (and leaves a long-press selection mode).
//
// Outside selection mode, touches pass through untouched, so one-finger
// scrolling and tap-to-focus work as before. The pure helpers below are unit
// tested (web/test/).

import type { Terminal } from "@xterm/xterm";

/** A terminal cell; `row` is an absolute buffer line (scrollback included). */
export type Cell = { col: number; row: number };

export type Rect = { left: number; top: number; width: number; height: number };

export const LONG_PRESS_MS = 480;
export const MOVE_SLOP = 10;
const EDGE_SCROLL_MS = 80;

/** The cell under a point (client CSS px), clamped to the visible grid. */
export function cellFromPoint(x: number, y: number, rect: Rect, cols: number, rows: number, viewportY: number): Cell {
  const cw = rect.width / Math.max(cols, 1);
  const ch = rect.height / Math.max(rows, 1);
  const col = Math.min(cols - 1, Math.max(0, Math.floor((x - rect.left) / (cw || 1))));
  const row = Math.min(rows - 1, Math.max(0, Math.floor((y - rect.top) / (ch || 1))));
  return { col, row: viewportY + row };
}

/** Characters that end a word, besides whitespace: quotes, brackets, pipes and box drawing. */
function isSeparator(ch: string): boolean {
  if (ch === "" || /^\s$/u.test(ch)) return true;
  if (`"'\`()[]{}<>|│`.includes(ch)) return true;
  const c = ch.codePointAt(0) ?? 0;
  return c >= 0x2500 && c <= 0x259f; // box drawing and block elements (TUI frames)
}

/**
 * The word around `col` in a line given as one string per cell ("" for an
 * empty cell; the second cell of a wide character repeats it). Returns
 * inclusive bounds, or null when `col` is blank or a separator.
 */
export function wordBounds(cells: readonly string[], col: number): { start: number; end: number } | null {
  if (col < 0 || col >= cells.length || isSeparator(cells[col]!)) return null;
  let start = col;
  let end = col;
  while (start > 0 && !isSeparator(cells[start - 1]!)) start--;
  while (end < cells.length - 1 && !isSeparator(cells[end + 1]!)) end++;
  return { start, end };
}

function index(c: Cell, cols: number): number {
  return c.row * cols + c.col;
}

/** term.select() arguments covering both cells (inclusive, in either order). */
export function selectionSpan(a: Cell, b: Cell, cols: number): { col: number; row: number; length: number } {
  const [from, to] = index(a, cols) <= index(b, cols) ? [a, b] : [b, a];
  return { col: from.col, row: from.row, length: index(to, cols) - index(from, cols) + 1 };
}

/**
 * The selection when dragging to `focus` from an anchor range (a word, or one
 * cell): it always keeps the whole anchor.
 */
export function extendSelection(anchor: { start: Cell; end: Cell }, focus: Cell, cols: number): { col: number; row: number; length: number } {
  if (index(focus, cols) < index(anchor.start, cols)) return selectionSpan(focus, anchor.end, cols);
  const end = index(focus, cols) > index(anchor.end, cols) ? focus : anchor.end;
  return selectionSpan(anchor.start, end, cols);
}

type Mode = "off" | "sticky" | "transient";

type Tracked = {
  id: number;
  x0: number;
  y0: number;
  x: number;
  y: number;
  start: Cell;
  moved: boolean;
  longPressed: boolean;
  dragging: boolean;
  /** This gesture is ours: xterm and WebKit do not see its moves. */
  own: boolean;
  /** Selection mode was on at touchstart, so the start was swallowed too. */
  ownFromStart: boolean;
  timer: ReturnType<typeof setTimeout> | undefined;
};

export type TouchSelection = {
  /** The keyboard bar's Select toggle: drag to select without a long press first. */
  setSelectMode(on: boolean): void;
  /** Clears the selection and leaves selection mode. */
  clear(): void;
};

/**
 * Wires touch selection to the terminal mounted in `host`. `post` sends
 * page -> native messages: `selectMode {on}`, `selection {has}` and
 * `editMenu {x, y, hasSelection}` (x, y in CSS px from the web view's top left).
 */
export function attachTouchSelection(term: Terminal, host: HTMLElement, post: (m: Record<string, unknown>) => void): TouchSelection {
  let mode: Mode = "off";
  let anchor: { start: Cell; end: Cell } | null = null;
  let touch: Tracked | null = null;
  let edgeTimer: ReturnType<typeof setInterval> | undefined;
  let hadSelection = false;

  const screen = (): HTMLElement => (host.querySelector(".xterm-screen") as HTMLElement | null) ?? host;
  const cellAt = (x: number, y: number): Cell =>
    cellFromPoint(x, y, screen().getBoundingClientRect(), term.cols, term.rows, term.buffer.active.viewportY);

  function setMode(next: Mode): void {
    const was = mode !== "off";
    mode = next;
    if (next === "off") anchor = null;
    if (was !== (next !== "off")) post({ type: "selectMode", on: next !== "off" });
  }

  function lineCells(row: number): string[] {
    const line = term.buffer.active.getLine(row);
    const cells: string[] = [];
    if (!line) return cells;
    let prev = "";
    for (let x = 0; x < term.cols; x++) {
      const cell = line.getCell(x);
      const ch = !cell ? "" : cell.getWidth() === 0 ? prev : cell.getChars();
      cells.push(ch);
      prev = ch;
    }
    return cells;
  }

  function selectWordAt(cell: Cell): void {
    const b = wordBounds(lineCells(cell.row), cell.col);
    if (!b) {
      anchor = null;
      term.clearSelection();
      return;
    }
    anchor = { start: { col: b.start, row: cell.row }, end: { col: b.end, row: cell.row } };
    term.select(b.start, cell.row, b.end - b.start + 1);
  }

  function extendTo(cell: Cell): void {
    if (!anchor || !term.hasSelection()) anchor = { start: touch?.start ?? cell, end: touch?.start ?? cell };
    const s = extendSelection(anchor, cell, term.cols);
    term.select(s.col, s.row, s.length);
  }

  function stopEdgeScroll(): void {
    clearInterval(edgeTimer);
    edgeTimer = undefined;
  }

  /** While the finger is in the top or bottom row, scroll so the selection can reach scrollback. */
  function edgeScroll(): void {
    if (!touch?.dragging) return stopEdgeScroll();
    const r = screen().getBoundingClientRect();
    const rowH = r.height / Math.max(term.rows, 1);
    const dir = touch.y < r.top + rowH ? -1 : touch.y > r.top + r.height - rowH ? 1 : 0;
    if (dir === 0) return stopEdgeScroll();
    term.scrollLines(dir);
    extendTo(cellAt(touch.x, touch.y));
    edgeTimer ??= setInterval(edgeScroll, EDGE_SCROLL_MS);
  }

  function find(list: TouchList, id: number): Touch | null {
    for (let i = 0; i < list.length; i++) if (list[i]!.identifier === id) return list[i]!;
    return null;
  }

  function release(): void {
    if (touch) clearTimeout(touch.timer);
    touch = null;
    stopEdgeScroll();
  }

  function swallow(e: TouchEvent): void {
    e.preventDefault();
    e.stopPropagation();
  }

  function onStart(e: TouchEvent): void {
    if (e.touches.length > 1) {
      // Two fingers: not a selection gesture.
      if (touch && !touch.own) release();
      return;
    }
    const t = e.changedTouches[0];
    if (!t) return;
    release();
    const own = mode !== "off";
    touch = {
      id: t.identifier, x0: t.clientX, y0: t.clientY, x: t.clientX, y: t.clientY,
      start: cellAt(t.clientX, t.clientY),
      moved: false, longPressed: false, dragging: false, own, ownFromStart: own,
      timer: setTimeout(onLongPress, LONG_PRESS_MS),
    };
    // In selection mode the touch is ours from the start: no scroll, no focus.
    if (own) swallow(e);
  }

  function onLongPress(): void {
    if (!touch || touch.moved) return;
    touch.longPressed = true;
    touch.own = true;
    selectWordAt(cellAt(touch.x, touch.y));
    if (mode === "off") setMode("transient");
  }

  function onMove(e: TouchEvent): void {
    if (!touch) return;
    const t = find(e.changedTouches, touch.id);
    if (!t) return;
    touch.x = t.clientX;
    touch.y = t.clientY;
    if (!touch.moved && Math.hypot(touch.x - touch.x0, touch.y - touch.y0) > MOVE_SLOP) {
      touch.moved = true;
      if (!touch.longPressed) clearTimeout(touch.timer);
    }
    if (!touch.own) return; // a normal scroll
    swallow(e);
    if (!touch.moved) return;
    touch.dragging = true;
    extendTo(cellAt(touch.x, touch.y));
    edgeScroll();
  }

  function onEnd(e: TouchEvent): void {
    if (!touch || !find(e.changedTouches, touch.id)) return;
    const t = touch;
    release();
    if (!t.own) {
      // A plain tap or scroll: a tap drops any selection, then goes on to xterm (focus).
      if (!t.moved && term.hasSelection()) term.clearSelection();
      return;
    }
    // Ours: no synthesized mouse events (xterm would clear the selection on mousedown).
    e.preventDefault();
    // xterm's gesture tracker saw this touch start only when it began outside
    // selection mode (a long press): then it must see the end too.
    if (t.ownFromStart) e.stopPropagation();
    if (t.longPressed || t.dragging) {
      post({ type: "editMenu", x: Math.round(t.x), y: Math.round(t.y), hasSelection: term.hasSelection() });
    } else {
      // A tap in selection mode.
      term.clearSelection();
      anchor = null;
      if (mode === "transient") setMode("off");
    }
  }

  function onCancel(e: TouchEvent): void {
    if (touch && find(e.changedTouches, touch.id)) release();
  }

  const opts: AddEventListenerOptions = { capture: true, passive: false };
  host.addEventListener("touchstart", onStart, opts);
  host.addEventListener("touchmove", onMove, opts);
  host.addEventListener("touchend", onEnd, opts);
  host.addEventListener("touchcancel", onCancel, opts);

  term.onSelectionChange(() => {
    const has = term.hasSelection();
    if (has === hadSelection) return;
    hadSelection = has;
    post({ type: "selection", has });
  });

  return {
    setSelectMode(on: boolean): void {
      if (on) {
        setMode("sticky");
      } else {
        term.clearSelection();
        setMode("off");
      }
    },
    clear(): void {
      release();
      term.clearSelection();
      setMode("off");
    },
  };
}

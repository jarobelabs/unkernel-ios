// SPDX-License-Identifier: GPL-2.0-or-later
// Terminal size guards. Mirrors App/Sources/Core/TerminalGeometry.swift
// (unit-tested there): a fit that yields NaN, Infinity or less than one cell
// (a zero-size host mid-rotation) must never reach the guest.

export const MIN_COLS = 2;
export const MIN_ROWS = 1;
export const MAX_COLS = 1000;
export const MAX_ROWS = 500;

export function sanitizeSize(cols: unknown, rows: unknown): { cols: number; rows: number } | null {
  if (typeof cols !== "number" || typeof rows !== "number") return null;
  if (!Number.isFinite(cols) || !Number.isFinite(rows)) return null;
  const c = Math.floor(cols);
  const r = Math.floor(rows);
  if (c < MIN_COLS || r < MIN_ROWS) return null;
  return { cols: Math.min(c, MAX_COLS), rows: Math.min(r, MAX_ROWS) };
}

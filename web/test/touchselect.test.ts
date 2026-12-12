// SPDX-License-Identifier: GPL-2.0-or-later
import { test } from "node:test";
import assert from "node:assert/strict";
import { cellFromPoint, extendSelection, selectionSpan, wordBounds } from "../src/touchselect";

const rect = { left: 10, top: 20, width: 800, height: 480 }; // 80 x 24 cells of 10 x 20

test("cellFromPoint maps a point to a cell, offset by the viewport", () => {
  assert.deepEqual(cellFromPoint(10, 20, rect, 80, 24, 0), { col: 0, row: 0 });
  assert.deepEqual(cellFromPoint(10 + 35, 20 + 45, rect, 80, 24, 0), { col: 3, row: 2 });
  assert.deepEqual(cellFromPoint(10 + 35, 20 + 45, rect, 80, 24, 100), { col: 3, row: 102 });
});

test("cellFromPoint clamps to the grid", () => {
  assert.deepEqual(cellFromPoint(-50, -50, rect, 80, 24, 5), { col: 0, row: 5 });
  assert.deepEqual(cellFromPoint(5000, 5000, rect, 80, 24, 5), { col: 79, row: 28 });
});

const cells = (s: string) => [...s].map((c) => (c === " " ? "" : c));

test("wordBounds takes a whole code#state token", () => {
  const line = cells("code: abc123#xyz_state-456 ok");
  assert.deepEqual(wordBounds(line, 10), { start: 6, end: 25 });
  assert.deepEqual(wordBounds(line, 0), { start: 0, end: 4 });
});

test("wordBounds stops at quotes, brackets and box drawing", () => {
  const line = cells('│ "path/to/file" (x) │');
  assert.deepEqual(wordBounds(line, 5), { start: 3, end: 14 });
  assert.deepEqual(wordBounds(line, 18), { start: 18, end: 18 });
  assert.equal(wordBounds(line, 0), null);
});

test("wordBounds returns null on a blank cell or out of range", () => {
  const line = cells("a  b");
  assert.equal(wordBounds(line, 1), null);
  assert.equal(wordBounds(line, 9), null);
});

test("wordBounds keeps wide characters (their second cell repeats them)", () => {
  assert.deepEqual(wordBounds(["", "世", "世", "界", "界", ""], 3), { start: 1, end: 4 });
});

test("selectionSpan covers both cells in either order, across lines", () => {
  assert.deepEqual(selectionSpan({ col: 2, row: 5 }, { col: 4, row: 5 }, 80), { col: 2, row: 5, length: 3 });
  assert.deepEqual(selectionSpan({ col: 4, row: 6 }, { col: 78, row: 5 }, 80), { col: 78, row: 5, length: 7 });
});

test("extendSelection keeps the whole anchor word", () => {
  const anchor = { start: { col: 10, row: 3 }, end: { col: 14, row: 3 } };
  assert.deepEqual(extendSelection(anchor, { col: 12, row: 3 }, 80), { col: 10, row: 3, length: 5 });
  assert.deepEqual(extendSelection(anchor, { col: 20, row: 3 }, 80), { col: 10, row: 3, length: 11 });
  assert.deepEqual(extendSelection(anchor, { col: 2, row: 3 }, 80), { col: 2, row: 3, length: 13 });
  assert.deepEqual(extendSelection(anchor, { col: 0, row: 4 }, 80), { col: 10, row: 3, length: 71 });
});

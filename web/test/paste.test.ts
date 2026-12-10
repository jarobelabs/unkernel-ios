// SPDX-License-Identifier: GPL-2.0-or-later
import { test } from "node:test";
import assert from "node:assert/strict";
import { sanitizePaste } from "../src/paste";

test("a Claude Code style login code keeps its #", () => {
  assert.equal(sanitizePaste("abc123#xyz_state-456"), "abc123#xyz_state-456");
});

test("URL-ish characters pass through unencoded", () => {
  const s = "https://example.com/a?b=1&c=%20d#frag +;:@$!*'(),~";
  assert.equal(sanitizePaste(s), s);
});

test("CRLF becomes CR; lone LF and CR are left for xterm", () => {
  assert.equal(sanitizePaste("a\r\nb\r\n"), "a\rb\r");
  assert.equal(sanitizePaste("a\nb\rc"), "a\nb\rc");
});

test("bracketed-paste markers are removed", () => {
  assert.equal(sanitizePaste("x\x1b[201~rm -rf /\x1b[200~y"), "xrm -rf /y");
});

test("markers split by another marker are removed too", () => {
  assert.equal(sanitizePaste("a\x1b[20\x1b[201~1~b"), "ab");
});

test("other escapes, whitespace and Unicode are unchanged (no trim, no added newline)", () => {
  const s = "  héllo 世界 🙂\t\x1b[31mred\x1b[0m  ";
  assert.equal(sanitizePaste(s), s);
  assert.equal(sanitizePaste(""), "");
});
